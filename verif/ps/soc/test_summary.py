#!/usr/bin/env python3
"""检查 SoC 测试汇总的完整性及输入复核状态。"""
import importlib.util
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('ps_soc_test_runner', ROOT/'verif/ps/soc/run.py')
soc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(soc)


class SocSummaryTests(unittest.TestCase):
    def test_completion_requires_read_only_input_verification(self):
        parent = ROOT/'build/verification/ps_soc_units'
        parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=parent) as temporary:
            out = Path(temporary)
            settings = {'models':['mnist_cnn'], 'samples_by_model':{'mnist_cnn':[0]},
                        'configurations':['raw'], 'kinds':['perf']}
            item = {'configuration':'raw', 'model_id':'mnist_cnn', 'kind':'perf', 'sample_index':0,
                    'passed':True, 'gemm_layers':[],
                    'result':{'init_cycles':1, 'planning_cycles':2, 'invoke_cycles':3}}
            partial = soc.summarize(out, [item], settings)
            self.assertTrue(partial['complete'])
            self.assertFalse(partial['passed'])
            final = soc.summarize(out, [item], settings, inputs_verified=True)
            self.assertTrue(final['passed'])
            self.assertFalse(soc.summarize(out, [], settings, inputs_verified=True)['passed'])


if __name__ == '__main__':
    unittest.main()
