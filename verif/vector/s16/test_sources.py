#!/usr/bin/env python3
"""Check INT16 source selection and reference repacking without invoking RTL tools."""
import contextlib
import hashlib
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import patch
sys.dont_write_bytecode=True
sys.path.insert(0,str(Path(__file__).resolve().parents[3]))
from verif.vector.s16 import generate_vectors as vectors,run as runner,support
from verif.vector.s16.run_dw_window_boundary import build_diagnostics
sys.path.insert(0,str(vectors.HERE))
import run_real_top_vcs as vcs_runner


class S16SourceTests(unittest.TestCase):
    def setUp(self):
        parent=vectors.ROOT/'build/verification/unit/s16_sources';parent.mkdir(parents=True,exist_ok=True)
        temporary=tempfile.TemporaryDirectory(dir=parent);self.addCleanup(temporary.cleanup)
        self.directory=Path(temporary.name)

    def test_repacked_references_match_preserved_archive(self):
        archive=vectors.ROOT/'build/verification/vector/shared_integration_v6/verif/vector/cases/vector_engine'
        if not (archive/'s16_nmsis_var_cases.txt').is_file():self.skipTest('Preserved candidate archive is unavailable')
        sources=[vectors.DEFAULT_RAW/name for name in ('nmsis_dw_vectors.txt','nmsis_dw_midpoints.txt')]
        before=vectors.hashes(sources)
        variable=self.directory/'var.txt';wide=self.directory/'wide.txt'
        first=vectors.variable_cases(sources,variable);second=vectors.wide_cases(variable,wide)
        self.assertEqual(first['pixels'],270);self.assertEqual(second['pixels'],32);self.assertEqual(second['channels'],784)
        self.assertEqual(variable.read_bytes(),(archive/'s16_nmsis_var_cases.txt').read_bytes())
        self.assertEqual(wide.read_bytes(),(archive/'s16_nmsis_wide_cases.txt').read_bytes())
        self.assertEqual(vectors.hashes(sources),before)
        self.assertEqual(vectors.pool_cases(vectors.DEFAULT_POOL)['cases'],12)

    def test_reference_output_does_not_replace_existing_file(self):
        source=self.directory/'raw.txt';source.write_text('0000 00 0000000000000000 00000000 0000 00 0000\n')
        target=self.directory/'output.txt';target.write_text('preserved')
        with self.assertRaises(FileExistsError):vectors.variable_cases([source],target)
        self.assertEqual(target.read_text(),'preserved')

    def test_wide_reference_requires_all_channels(self):
        source=self.directory/'var.txt';source.write_text('01 01 8000 7fff\n0 0 0 0\n0 0\n')
        target=self.directory/'wide.txt'
        with self.assertRaises(ValueError):vectors.wide_cases(source,target)
        self.assertFalse(target.exists())

    def test_candidate_root_must_be_explicit(self):
        with contextlib.redirect_stderr(io.StringIO()),self.assertRaises(SystemExit) as error:
            runner.main(['--mode','candidate'])
        self.assertEqual(error.exception.code,2)

    def test_formal_cases_include_engine_and_real_top(self):
        self.assertIn('engine',runner.CASES)
        self.assertIn('real_top',runner.CASES)

    def test_boundary_diagnostic_inventory_keeps_individual_records(self):
        text='%Warning-WIDTH: a.sv:1:2: width\n  : ... note: In instance x\n-Info: detail\ncc: warning: caution\n'
        self.assertEqual(build_diagnostics(text),[
            ('%Warning-WIDTH: a.sv:1:2: width',': ... note: In instance x'),
            ('-Info: detail',''),('cc: warning: caution','')])

    def test_reviewed_diagnostic_requires_exact_location_and_instance(self):
        warning='%Warning-CMPCONST: /tmp/unit.sv:7:2: Comparison is constant due to limited range'
        instance=": ... note: In instance 'unit.path'"
        code=f'print({warning!r});print({instance!r})'
        support.command([sys.executable,'-c',code],self.directory/'accepted.log',reviewed={(warning,instance)})
        with self.assertRaises(ValueError):
            support.command([sys.executable,'-c',code],self.directory/'rejected.log',reviewed={(warning,instance+'x')})
        with self.assertRaises(ValueError):
            support.command([sys.executable,'-c',code],self.directory/'strict.log')

    def test_engine_completion_records_are_exact_and_unique(self):
        manifest=self.directory/'vectors.json'
        manifest.write_text(json.dumps({'variable':{'channels':2271},'wide':{'channels':784}}))
        bundle=[None,None,None,manifest]
        lines=['S16_DW_FIRST_PASS cycles=123 values=200,-150',
               'S16_DW_FAULT_PASS cases=8 recovery_cycles=123',
               'S16_DW_NMSIS_PASS cases=270 outputs=2271',
               'S16_DW_NMSIS_PASS cases=32 outputs=784',
               'S16_POOL_NMSIS_PASS cases=12',
               'S16_POOL_ONE_BY_ONE_PASS cases=2 outputs=136 channels=17 positions=4',
               'S16_ADDRESS_PREFETCH_CHECK snapshot_cycles=20 pool_starts=10']
        runner.check_engine_records('\n'.join(lines),bundle)
        for altered in (lines+[lines[-1]],lines[:-1],lines[:2]+[lines[2]+'0']+lines[3:],
                        lines[:-1]+['S16_ADDRESS_PREFETCH_CHECK snapshot_cycles=0 pool_starts=10']):
            with self.assertRaises(ValueError):runner.check_engine_records('\n'.join(altered),bundle)

    def test_real_top_completion_record_is_exact_and_unique(self):
        marker='S16_REAL_TOP_PASS tasks=2 outputs=16384,-180 bias_page_cross=1 output_page_cross=1 irq_ack=1'
        runner.check_real_top_records('other output\n'+marker+'\n- $finish')
        for text in ('',marker+' extra',marker+'\n'+marker,marker.replace('irq_ack=1','irq_ack=0'),
                     'prefix '+marker):
            with self.assertRaises(ValueError):runner.check_real_top_records(text)

    def test_review_configuration_is_bound_to_case_and_stage(self):
        source=self.directory/'input.sv';source.write_text('module sample; endmodule\n')
        tool=self.directory/'verilator';tool.write_text('frontend')
        backend=self.directory/'verilator_bin';backend.write_text('backend')
        identity=hashlib.sha256(json.dumps(support.hashes([source]),sort_keys=True,separators=(',',':')).encode()).hexdigest()
        record={'configuration':{'source_root':str(self.directory),'input_set_sha256':identity,
                   'flags':['--assert'],'frontend_sha256':support.digest(tool),'backend_sha256':support.digest(backend)},
                'stages':{'lint':['--lint-only'],'generation':['--binary']},
                'diagnostics':[{'message':'warning','instance':'instance'}]}
        audit=self.directory/'review.json';audit.write_text(json.dumps(record))
        args=SimpleNamespace(verilator=str(tool))
        with patch.object(runner,'review_path',side_effect=lambda name,production=False:audit if name=='real_top' else None):
            check=lambda name,stage,options:runner.reviewed_lint(self.directory,[source],['--assert'],args,stage,options,name)
            self.assertEqual(check('real_top','lint',['--lint-only']),{('warning','instance')})
            self.assertEqual(check('real_top','generation',['--binary']),{('warning','instance')})
            self.assertIsNone(check('engine','lint',['--lint-only']))
            self.assertIsNone(check('real_top','generation',['--lint-only']))
            source.write_text('changed')
            self.assertIsNone(check('real_top','lint',['--lint-only']))

    def test_vcs_container_arguments_and_diagnostics(self):
        command=vcs_runner.launcher_command(['/path/tool','a b'])
        self.assertEqual(command,[str(vcs_runner.LAUNCHER),'/path/tool','a b'])
        log=self.directory/'vcs.log';log.write_text('COMMAND: test\nSimulation finished\n')
        vcs_runner.reject_diagnostics(log)
        for diagnostic in ('Warning-[EXAMPLE] diagnostic','Error-[EXAMPLE] diagnostic','Fatal: failure'):
            log.write_text('COMMAND: test\n'+diagnostic+'\n')
            with self.assertRaises(ValueError):vcs_runner.reject_diagnostics(log)

    def test_vcs_launcher_identity_tracks_configuration_and_injected_files(self):
        with patch.object(vcs_runner,'ROOT',self.directory),patch.dict('os.environ',
                {'VCS_LXC_CONTAINER':'test-container','VCS_LXC_USER':'test-user'},clear=True):
            before=vcs_runner.launcher_identity()
            injected=self.directory/'build/vcs/python_deps';injected.mkdir(parents=True)
            (injected/'module.py').write_text('value=1\n')
            after=vcs_runner.launcher_identity()
        self.assertEqual(before['container'],'test-container')
        self.assertEqual(before['user'],'test-user')
        self.assertFalse(before['python_deps_present'])
        self.assertTrue(after['python_deps_present'])
        self.assertNotEqual(before,after)

    def test_vcs_timeout_retains_unconfirmed_status_if_audit_also_fails(self):
        out=self.directory/'run';out.mkdir()
        def fake_command(argv,log,**kwargs):
            if log.name in ('compile.log','container_inputs_after.log'):
                raise subprocess.TimeoutExpired(argv,1)
            log.write_text('COMMAND: test\n')
        catalog={'npu_axil_top':out/'a.sv','s16_status_capture':out/'b.sv'}
        with patch.object(vcs_runner,'output_directory',return_value=out), \
             patch.object(vcs_runner.shutil,'which',return_value='/bin/true'), \
             patch.object(vcs_runner,'module_catalog',return_value=catalog), \
             patch.object(vcs_runner,'with_dependencies',side_effect=lambda sources,root:sources), \
             patch.object(vcs_runner,'observers',side_effect=lambda sources,root:sources), \
             patch.object(vcs_runner,'input_files',return_value=[]), \
             patch.object(vcs_runner,'command',side_effect=fake_command):
            with self.assertRaises(subprocess.TimeoutExpired):vcs_runner.main(['--timeout','1'])
        result=json.loads((out/'summary.json').read_text())
        self.assertEqual(result['container_process_status'],'unconfirmed_after_timeout')
        self.assertIn('audit_error',result)
        self.assertFalse(result['passed'])


if __name__=='__main__':unittest.main()
