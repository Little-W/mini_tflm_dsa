#!/usr/bin/env python3
"""检查矩阵回归运行目录隔离。"""
import importlib.util
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('matrix_layout', ROOT / 'verif/compute/matrix_layout/run.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class MatrixOutputTests(unittest.TestCase):
    def test_unique_run_preserves_existing_data(self):
        parent = ROOT / 'build/verification/matrix_layout_tests'
        parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=parent) as temp:
            base = Path(temp) / 'runs'
            first = module.new_run_directory(base)
            (first / 'sentinel').write_text('keep')
            second = module.new_run_directory(base)
            self.assertNotEqual(first, second)
            self.assertEqual((first / 'sentinel').read_text(), 'keep')
            self.assertTrue(second.is_relative_to(base))

    def test_outside_build_and_whitespace_rejected(self):
        with self.assertRaises(ValueError):
            module.output_path(ROOT / 'test')
        with self.assertRaises(ValueError):
            module.output_path(ROOT / 'build' / 'space in path')


if __name__ == '__main__':
    unittest.main()
