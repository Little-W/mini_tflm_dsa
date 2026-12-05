#!/usr/bin/env python3
"""Check explicit read-only revalidation interfaces and JSON preservation."""
import hashlib
import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT=Path(__file__).resolve().parents[3]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT))
from verif.tflm.model_benchmark import run as bench


def load(name,path):
    spec=importlib.util.spec_from_file_location(name,path)
    module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
    return module


recheck=load('readonly_storage_recheck',ROOT/'verif/performance/support/gemmini_comparison/recheck_storage_models.py')


class RecheckReadonlyTests(unittest.TestCase):
    def setUp(self):
        parent=ROOT/'build/verification/unit/recheck_readonly'
        parent.mkdir(parents=True,exist_ok=True)
        temporary=tempfile.TemporaryDirectory(dir=parent);self.addCleanup(temporary.cleanup)
        self.directory=Path(temporary.name)

    @staticmethod
    def digest(path):
        return hashlib.sha256(Path(path).read_bytes()).hexdigest()

    def test_readonly_call_passes_false_explicitly(self):
        flags=[]
        def validator(value,*,write=True):
            flags.append(write);return value
        self.assertEqual(recheck._readonly_call(validator,7),7)
        self.assertEqual(flags,[False])

    def test_legacy_validator_is_rejected_before_call(self):
        calls=[]
        def legacy(value):calls.append(value)
        def generic(value,**kwargs):calls.append(value)
        for validator in (legacy,generic):
            with self.subTest(validator=validator.__name__):
                with self.assertRaisesRegex(ValueError,'write=False'):
                    recheck._readonly_call(validator,7)
        self.assertEqual(calls,[])

    def test_snapshot_covers_json_and_detects_replacement(self):
        path=self.directory/'result.json';path.write_text('{"passed":true}\n')
        snapshot=recheck._snapshot((self.directory,),self.digest)
        self.assertEqual(snapshot[str(path)]['sha256'],self.digest(path))
        with self.assertRaisesRegex(ValueError,'assets changed'):
            with recheck._preserve_inputs((self.directory,),self.digest):
                replacement=self.directory/'replacement.tmp'
                replacement.write_bytes(path.read_bytes());replacement.replace(path)

    def test_snapshot_checks_json_even_when_validation_raises(self):
        path=self.directory/'settings.json';path.write_text('{}')
        with self.assertRaisesRegex(ValueError,'assets changed'):
            with recheck._preserve_inputs((self.directory,),self.digest):
                path.write_text('{"changed":true}')
                raise RuntimeError('validation interrupted')

    def test_validate_case_false_preserves_existing_json_on_failure(self):
        path=self.directory/'result.json';path.write_text('{"preserved":true}')
        original=path.read_bytes()
        case=dict(config={},prepared_dir=str(self.directory),kind='perf',model_id='mnist_cnn',
            sample_index=0,mode=0,mode_name='software',model={},firmware_elf_sha256='elf',
            sample={'input':{'sha256':'input'}})
        simulator=dict(passed=True,cpu_profile_matches_build=True,dma_bursts_within_limit=True,result_words=[])
        with recheck._preserve_inputs((self.directory,),self.digest),patch.object(bench,'write_json') as writer:
            result=recheck._readonly_call(bench.validate_case,self.directory,case,{'result_fields':[]},simulator,
                                         latency=0,window_lanes=8)
        self.assertFalse(result['passed']);writer.assert_not_called()
        self.assertEqual(path.read_bytes(),original)

    def test_ps_validation_false_preserves_existing_json(self):
        ps=load('readonly_ps_validator',ROOT/'verif/ps/soc/run.py')
        (self.directory/'run.log').write_text('')
        (self.directory/'case.json').write_text('{}')
        path=self.directory/'result.json';path.write_text('{"preserved":true}')
        original=path.read_bytes()
        binary=self.directory/'simulator';binary.write_bytes(b'identity')
        result={'case_dir':str(self.directory),'layers':[],'checks':{},
                'network':{'jobs':0,'capacity_retries':0,'npu_errors':0}}
        with recheck._preserve_inputs((self.directory,),self.digest),\
                patch.object(ps,'parse_jobs',return_value=[]),patch.object(ps,'logical_layers',return_value=[]),\
                patch.object(ps,'verify_stream',return_value={'passed':True}),patch.object(ps.bench,'write_json') as writer:
            value=recheck._readonly_call(ps.validate_result,result,'raw',binary,ps.digest(Path(ps.__file__)))
        self.assertTrue(value['passed']);writer.assert_not_called()
        self.assertEqual(path.read_bytes(),original)


if __name__=='__main__':
    unittest.main()
