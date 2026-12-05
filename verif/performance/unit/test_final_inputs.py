"""验证性能测量使用的程序和源码摘要。"""
import hashlib
import importlib.util
import json
from pathlib import Path
import unittest

from unit_paths import ROOT, temporary_directory

spec = importlib.util.spec_from_file_location('performance_final', ROOT/'verif/performance/final/run.py')
final = importlib.util.module_from_spec(spec)
spec.loader.exec_module(final)


class PerformanceInputsTest(unittest.TestCase):
    def test_build_inputs_must_match_recorded_bytes(self):
        with temporary_directory() as temporary:
            root = Path(temporary)
            planner = root / 'planner'
            planner.mkdir()
            source = root / 'source.c'
            source.write_bytes(b'source')
            binary = planner / 'planner.so'
            binary.write_bytes(b'binary')
            checksum = lambda path: hashlib.sha256(path.read_bytes()).hexdigest()
            manifest = {'returncode': 0, 'sources_unchanged_during_build': True,
                        'source_sha256': {str(source): checksum(source)}, 'binary_sha256': checksum(binary)}
            path = planner / 'build.json'
            path.write_text(json.dumps(manifest))
            collected = {}
            final.record_build_inputs(root, 'planner', 'example', collected)
            self.assertEqual(collected[str(source)], checksum(source))
            self.assertEqual(collected[str(binary)], checksum(binary))
            binary.write_bytes(b'changed')
            with self.assertRaises(ValueError):
                final.record_build_inputs(root, 'planner', 'example', {})
            binary.write_bytes(b'binary')
            source.write_bytes(b'changed')
            with self.assertRaises(ValueError):
                final.record_build_inputs(root, 'planner', 'example', {})
            manifest['source_sha256'] = {}
            path.write_text(json.dumps(manifest))
            with self.assertRaises(ValueError):
                final.record_build_inputs(root, 'planner', 'example', {})


if __name__ == '__main__':
    unittest.main()
