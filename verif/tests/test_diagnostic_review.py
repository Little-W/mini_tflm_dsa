#!/usr/bin/env python3
"""检查诊断审核的参数与源码摘要匹配。"""
import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('diagnostic_review', ROOT/'verif/conv/frontend/tools/diagnostics.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class DiagnosticReviewTests(unittest.TestCase):
    def test_profile_requires_exact_scope_and_source(self):
        parent = ROOT/'build/verification/diagnostic_review_tests'
        parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=parent) as temporary:
            directory = Path(temporary)
            source = directory/'test.sv'
            source.write_text('module test; endmodule\n')
            warning = f'%Warning-UNUSEDSIGNAL: {source}:1:8: Signal is not used: signal'
            entry = {'code':'UNUSEDSIGNAL', 'file':str(source.relative_to(ROOT)), 'line':1, 'column':8,
                     'message':'Signal is not used: signal', 'source_sha256':hashlib.sha256(source.read_bytes()).hexdigest(),
                     'reason':'测试使用固定参数。'}
            scope = {'top':'test', 'simulator_kind':'verilator', 'simulator_sha256':'a'*64,
                     'testbench_sha256':'b'*64, 'parameters':{'SIZE':4}}
            profile = {'name':'size4', 'scope_sha256':module.scope_sha256(scope),
                       'scope_summary':scope, 'warnings':[entry]}
            manifest = directory/'review.json'
            manifest.write_text(json.dumps({'profiles':[profile]}))
            name, reviewed, pending = module.review_profile_warnings([warning],ROOT,manifest,scope)
            self.assertEqual(name,'size4')
            self.assertIn(warning,reviewed)
            self.assertEqual(pending,[])
            different_scope = dict(scope, parameters={'SIZE':8})
            _, _, pending = module.review_profile_warnings([warning],ROOT,manifest,different_scope)
            self.assertEqual(pending,[warning])
            manifest.write_text(json.dumps({'profiles':[profile,dict(profile,name='second')]}))
            with self.assertRaises(ValueError):
                module.review_profile_warnings([warning],ROOT,manifest,scope)
            for bad_digest in ('a', 'a'*63, 'A'*64, 'a'*64+'0', 'g'*64):
                manifest.write_text(json.dumps({'profiles':[dict(profile,scope_sha256=bad_digest)]}))
                with self.assertRaises(ValueError):
                    module.review_profile_warnings([warning],ROOT,manifest,scope)
            manifest.write_text(json.dumps({'profiles':[dict(profile,scope_summary=different_scope)]}))
            with self.assertRaises(ValueError):
                module.review_profile_warnings([warning],ROOT,manifest,scope)
            self.assertEqual(module.scope_sha256(scope),module.scope_sha256(dict(reversed(list(scope.items())))))
            manifest.write_text(json.dumps({'profiles':[profile]}))
            source.write_text('module changed; endmodule\n')
            _, _, pending = module.review_profile_warnings([warning],ROOT,manifest,scope)
            self.assertEqual(pending,[warning])


if __name__ == '__main__':
    unittest.main()
