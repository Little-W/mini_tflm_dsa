"""检查编译诊断只在完整配置匹配时被接受。"""
import hashlib
import importlib.util
import json
from pathlib import Path
import unittest

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('compute_core_runner', HERE/'run.py')
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)


class Profile:
    def __init__(self, scope, entries):
        encoded = json.dumps(scope, sort_keys=True, separators=(',', ':'), ensure_ascii=True).encode()
        config = {key:scope[key] for key in ('top','size','k','seed','ia_start_delay','compressed_store','jobs')}
        self.contents = {'profiles': [{'scope_sha256': hashlib.sha256(encoded).hexdigest(),
                                       'configuration':config, 'warnings': entries}]}

    def read_text(self):
        return json.dumps(self.contents)


class DiagnosticReviewTests(unittest.TestCase):
    def setUp(self):
        self.scope = {'top':'tb', 'size':16, 'k':51, 'seed':42, 'ia_start_delay':0,
                      'compressed_store':True, 'jobs':1,
                      'tools':{'frontend':'a', 'backend':'b'}, 'sources':{'rtl':'c'}}
        self.entry = {'code':'WIDTHTRUNC', 'file':'rtl/npu/ps_compact/ps_frame_store.sv',
                      'line':611, 'column':54, 'message':'example', 'reason':'已审核'}
        self.profile = Profile(self.scope, [self.entry])
        self.warning = f"%Warning-WIDTHTRUNC: {runner.ROOT / self.entry['file']}:611:54: example"

    def test_exact_review(self):
        self.assertEqual(len(runner.review_diagnostics(self.warning,self.scope,self.profile)),1)

    def test_changed_scope_and_unknown_warning_fail(self):
        for scope, warning in ((self.scope | {'size':8}, self.warning),
                               (self.scope | {'tools':{'frontend':'a','backend':'changed'}}, self.warning),
                               (self.scope | {'sources':{'rtl':'changed'}}, self.warning),
                               (self.scope, self.warning.replace('example','different')),
                               (self.scope, 'cc1plus: warning: unknown option'),
                               (self.scope, 'warning: backend warning')):
            with self.subTest(scope=scope, warning=warning), self.assertRaises(RuntimeError):
                runner.review_diagnostics(warning,scope,self.profile)

    def test_duplicate_warning_fails(self):
        with self.assertRaises(RuntimeError):
            runner.review_diagnostics(self.warning+'\n'+self.warning,self.scope,self.profile)

    def test_clean_build_does_not_require_profile(self):
        self.assertEqual(runner.review_diagnostics('build complete',{'size':4},self.profile),[])


if __name__ == '__main__':
    unittest.main()
