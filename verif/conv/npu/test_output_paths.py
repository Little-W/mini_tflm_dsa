#!/usr/bin/env python3
"""Check output confinement and binary reuse without running NPU simulation."""
import hashlib
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('conv_npu_output_runner', ROOT / 'verif/conv/npu/run.py')
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)


class OutputPathTests(unittest.TestCase):
    def setUp(self):
        parent = ROOT / 'build/verification/conv/layout_check'
        parent.mkdir(parents=True, exist_ok=True)
        self.base = Path(tempfile.mkdtemp(prefix='npu_output_test_', dir=parent))

    def test_outside_build_is_rejected(self):
        for script in ('verif/conv/dma/run.py', 'verif/conv/npu/run.py'):
            with self.subTest(script=script):
                env = runner.tool_environment(self.base)
                result = subprocess.run([sys.executable, str(ROOT / script), '--out', '/tmp/conv_forbidden'],
                                        cwd=self.base, env=env, capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('Verification output must be beneath', result.stderr)

    def test_command_uses_build_directory_and_tmp(self):
        result = runner.command(['/bin/sh', '-c',
                                 'printf "%s\n%s\n" "$PWD" "$TMPDIR"; printf ok > relative.txt'],
                                self.base / 'command.log')
        lines = (self.base / 'command.log').read_text().splitlines()
        self.assertEqual(result, 0)
        self.assertIn(str(self.base), lines)
        self.assertIn(str(self.base / 'tmp'), lines)
        self.assertEqual((self.base / 'relative.txt').read_text(), 'ok')

    def test_reuse_preserves_original_and_writes_new_run(self):
        old = self.base / 's16'
        (old / 'obj').mkdir(parents=True)
        binary = old / 'obj/Vtb_conv_npu'
        binary.write_bytes(b'fixture simulator\n')
        source = ROOT / 'rtl/npu/conv/im2col/conv_im2col_pkg.sv'
        digest = lambda path: hashlib.sha256(path.read_bytes()).hexdigest()
        manifest = {'size': 16, 'bus_width': 32, 'shared_bank_bytes': 2048,
                    'address_width': 19, 'ia_compact_enable': 0, 'vector_pe_count': 16,
                    'ps_storage_rows': 0, 'oa_s16_fifo_banks_max': 0, 'shared_bank_count': 6,
                    'cache_sets': 2, 'cache_ways': 2, 'cache_line_bytes': 16,
                    'ps_compress': True, 'pool_bytes': 16384, 'force_raw': False,
                    'lint_only': False, 'returncode': 0, 'sources_unchanged_during_build': True,
                    'source_sha256': {str(source.relative_to(ROOT)): digest(source)},
                    'binary_sha256': digest(binary)}
        (old / 'build.json').write_text(json.dumps(manifest))
        before = {p.relative_to(self.base): digest(p) for p in self.base.rglob('*') if p.is_file()}

        def suite(binary_path, out, name, tasks, *args, **kwargs):
            self.assertEqual(binary_path, binary)
            self.assertNotEqual(out, old)
            self.assertEqual(out.parent.parent, self.base)
            (out / 'fixture_run.log').write_text('fixture\n')
            return {'passed': True, 'measurements': [{'int32_checks': 1}]}

        argv = ['run.py', '--out', str(self.base), '--skip-build', '--smoke', '--cache-sets', '2',
                '--bus-width', '32', '--shared-bank-bytes', '2048', '--shared-bank-count', '6',
                '--ia-compact-enable', '0']
        config = {'IM2COL_CACHE_BYTES': 4096, 'SHARED_BANK_BYTES': 2048, 'SHARED_BANK_COUNT': 6}
        with patch.object(sys, 'argv', argv), patch.object(runner, 'selected_config', return_value=config), \
             patch.object(runner, 'source_files', return_value=([], [], [source])), \
             patch.object(runner, 'make_reference', return_value=object()), \
             patch.object(runner, 'task', return_value=self.base / 'case'), \
             patch.object(runner, 'run_suite', side_effect=suite):
            self.assertEqual(runner.main(), 0)
        self.assertEqual(before, {name: digest(self.base / name) for name in before})
        runs = list(self.base.glob('run-*'))
        self.assertEqual(len(runs), 1)
        self.assertTrue((runs[0] / 'summary.json').is_file())
        self.assertTrue((runs[0] / 's16/binary_reuse.json').is_file())


if __name__ == '__main__':
    unittest.main()
