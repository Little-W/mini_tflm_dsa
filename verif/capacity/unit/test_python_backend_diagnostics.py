"""Exercise exact diagnostic review without invoking an RTL compiler."""
import copy
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT=Path(__file__).resolve().parents[3]
sys.dont_write_bytecode=True
sys.path.insert(0,str(Path(__file__).resolve().parent))
from unit_paths import configure_temporary_files
configure_temporary_files()
sys.path.insert(0,str(ROOT))
from veri.python_model import diagnostics as api
from verif.conv.im2col_cache_config.run_build_entrypoints import capture_backend


class PythonBackendDiagnosticTests(unittest.TestCase):
    def setUp(self):
        self.temporary=tempfile.TemporaryDirectory(prefix='backend-diagnostics-')
        self.addCleanup(self.temporary.cleanup)
        self.directory=Path(self.temporary.name)
        self.source=self.directory/'tb.sv';self.source.write_text('module tb; endmodule\n')
        self.frontend=self.directory/'verilator';self.frontend.write_text('frontend')
        self.backend=self.directory/'verilator_bin';self.backend.write_text('backend')
        self.manifest=self.directory/'review.json';self.manifest.write_text('{"profiles": []}\n')
        self.out=self.directory/'output';self.out.mkdir()
        self.work=self.out/'work';self.work.mkdir()
        self.command=[str(self.frontend),'--cc','--top-module','tb','-Wall','-Wno-fatal',str(self.source)]
        self.inputs={str(self.source.relative_to(ROOT)):api.digest(self.source)}
        self.warning=f'%Warning-PINMISSING: {self.source}:1:8: Cell has missing pin: req'
        self.version='Verilator test'
        self.scope=dict(top='tb',simulator_kind='verilator',simulator_sha256=api.digest(self.frontend),
            verilator_backend_sha256=api.digest(self.backend),simulator_version=self.version,
            testbench_sha256=api.digest(self.source),source_sha256=self.inputs,stage='unit',
            parameters=[value.replace(str(self.out),'<OUTPUT>') for value in self.command[1:]])

    def approve(self,count=1):
        item=dict(code='PINMISSING',file=str(self.source.relative_to(ROOT)),line=1,column=8,
            message='Cell has missing pin: req',source_sha256=api.digest(self.source),
            reason='The test configuration intentionally leaves this specific observed output unused.',occurrences=count)
        summary={key:self.scope[key] for key in ('top','simulator_kind','simulator_sha256','testbench_sha256','parameters')}
        self.manifest.write_text(json.dumps(dict(profiles=[dict(name='unit',scope_sha256=api.scope_sha256(self.scope),
            scope_summary=summary,warnings=[item])])) )

    def simulate(self,warnings=(),*,change=None):
        def run(command,**kwargs):
            if '--version' in command:
                return subprocess.CompletedProcess(command,0,self.version+'\n','')
            kwargs['stdout'].write('\n'.join(warnings)+'\n')
            if change:change()
            return subprocess.CompletedProcess(command,0)
        with patch.object(api.shutil,'which',return_value=str(self.frontend)),patch.object(api.subprocess,'run',side_effect=run):
            return api.run_verilator(self.command,cwd=self.work,env={'PATH':'controlled'},inputs=self.inputs,
                top='tb',testbench=self.source,output_root=self.out,stage='unit',review_manifest=self.manifest)

    def test_category_suppression_is_rejected(self):
        api.validate_command(self.command)
        for code in ('PINMISSING','LATCH','MULTIDRIVEN','UNUSED','WIDTHTRUNC'):
            with self.assertRaises(ValueError):api.validate_command(self.command+['-Wno-'+code])
            with self.assertRaises(ValueError):api.validate_command(self.command+['--Wno-'+code])

    def test_tool_override_environment_is_removed(self):
        original={name:'external' for name in api.OVERRIDES};original['PATH']='kept'
        self.assertEqual(api.clean_environment(original),{'PATH':'kept'})
        self.assertIn('VERILATOR_BIN',original)

    def test_unknown_diagnostic_fails_and_persists_report(self):
        with self.assertRaisesRegex(ValueError,'Unreviewed'):self.simulate([self.warning])
        report=json.loads((self.out/'unit_diagnostics.json').read_text())
        self.assertFalse(report['passed']);self.assertEqual(report['warnings'],[self.warning])
        self.assertEqual(report['unreviewed_profile']['warnings'][0]['reason'],'')
        self.assertEqual(report['unreviewed_profile']['warnings'][0]['occurrences'],1)
        self.assertTrue((self.out/'unit.log').is_file())

    def test_exact_diagnostic_can_be_reviewed(self):
        self.approve()
        report=self.simulate([self.warning])
        self.assertTrue(report['passed']);self.assertEqual(report['review']['profile'],'unit')
        self.assertEqual(report['review']['occurrences'][0]['count'],1)

    def test_same_code_different_pin_or_location_is_rejected(self):
        self.approve()
        for warning in (self.warning.replace('pin: req','pin: data'),self.warning.replace(':1:8:',':2:8:')):
            with self.assertRaises(ValueError):api.review([warning],self.manifest,self.scope)

    def test_modified_source_is_rejected(self):
        self.approve();self.source.write_text('module changed; endmodule\n')
        with self.assertRaises(ValueError):api.review([self.warning],self.manifest,self.scope)

    def test_macro_stage_and_tool_changes_require_new_review(self):
        self.approve()
        for key,value in (('stage','json'),('simulator_sha256','b'*64),
                          ('parameters',self.scope['parameters']+['-DSIZE=32'])):
            scope=copy.deepcopy(self.scope);scope[key]=value
            with self.assertRaises(ValueError):api.review([self.warning],self.manifest,scope)

    def test_duplicate_and_disappeared_diagnostics_are_rejected(self):
        self.approve()
        for warnings in ([self.warning,self.warning],[]):
            with self.assertRaisesRegex(ValueError,'occurrence counts'):api.review(warnings,self.manifest,self.scope)
        self.approve(count=2)
        self.assertEqual(api.review([self.warning,self.warning],self.manifest,self.scope)['occurrences'][0]['count'],2)

    def test_unrecognized_warning_format_is_rejected(self):
        with self.assertRaises(ValueError):api.review(['%Warning: unknown diagnostic'],self.manifest,self.scope)

    def test_backend_tool_change_during_execution_is_rejected(self):
        with self.assertRaisesRegex(ValueError,'backend changed'):
            self.simulate(change=lambda:self.backend.write_text('changed'))

    def test_input_change_during_execution_is_rejected(self):
        with self.assertRaisesRegex(ValueError,'Input source changed'):
            self.simulate(change=lambda:self.source.write_text('changed'))

    def test_review_manifest_change_during_execution_is_rejected(self):
        with self.assertRaisesRegex(ValueError,'manifest changed'):
            self.simulate(change=lambda:self.manifest.write_text('{"profiles": [], "changed": true}'))

    def test_actual_backend_capture_has_no_category_suppression(self):
        arguments,captured,files=capture_backend(self.directory/'capture','verilator',8192,{})
        self.assertIn('--cc',captured.command);self.assertIn('-Wall',captured.command)
        self.assertIn('-DTB_IM2COL_CACHE_BYTES=8192',captured.command)
        self.assertEqual([value for value in captured.command if value.startswith('-Wno-')],['-Wno-fatal'])
        self.assertIn(str(ROOT/'verif/monitors/support/ia_loader_ctrl_observer.sv'),captured.command)
        api.validate_command(captured.command)

    def test_warning_free_execution_needs_no_exception_profile(self):
        self.assertTrue(self.simulate()['passed'])

    def test_error_diagnostic_cannot_pass_with_zero_exit_status(self):
        with self.assertRaisesRegex(ValueError,'Verilator failed'):
            self.simulate(['%Error: invalid tool output'])

    def test_empty_reason_and_duplicate_profile_are_rejected(self):
        self.approve()
        contents=json.loads(self.manifest.read_text())
        contents['profiles'][0]['warnings'][0]['reason']=' '
        self.manifest.write_text(json.dumps(contents))
        with self.assertRaises(ValueError):api.review([self.warning],self.manifest,self.scope)
        self.approve();contents=json.loads(self.manifest.read_text())
        contents['profiles'].append(dict(contents['profiles'][0],name='duplicate'))
        self.manifest.write_text(json.dumps(contents))
        with self.assertRaises(ValueError):api.review([self.warning],self.manifest,self.scope)


if __name__=='__main__':unittest.main()
