#!/usr/bin/env python3
"""检查前端回归与定向测试之间的输出目录。"""
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('frontend_suite', ROOT/'verif/conv/frontend/tools/run_rtl_suite.py')
suite = importlib.util.module_from_spec(spec)
spec.loader.exec_module(suite)


class FrontendSuitePathsTest(unittest.TestCase):
    def test_directed_results_are_read_from_isolated_output(self):
        parent = ROOT/'build/verification/frontend_suite_units'
        parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=parent) as temporary:
            output = Path(temporary)/'suite'

            def directed(command, **kwargs):
                target = Path(command[command.index('--out')+1])
                self.assertFalse(target.exists())
                target.mkdir()
                for name in ('span', 'control'):
                    (target/f'rtl_{name}_status.json').write_text(json.dumps({'status':'PASS'}))
                return subprocess.CompletedProcess(command, 0)

            with patch.object(sys, 'argv', ['suite', '--out', str(output)]), \
                 patch.object(suite.shutil, 'which', return_value='/usr/bin/true'), \
                 patch.object(suite.subprocess, 'check_output', return_value='test tool'), \
                 patch.object(suite.subprocess, 'run', side_effect=directed), \
                 patch.object(suite, 'run', return_value={'status':'PASS'}):
                suite.main()
            self.assertTrue(json.loads((output/'summary.json').read_text())['passed'])
            self.assertTrue((output/'directed/artifacts/rtl_span_status.json').is_file())


if __name__ == '__main__':
    unittest.main()
