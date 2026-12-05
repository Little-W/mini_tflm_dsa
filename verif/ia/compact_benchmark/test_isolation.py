#!/usr/bin/env python3
"""验证 IA 测试的输出隔离与只读构建检查。"""
import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
from paths import ROOT, allocate_output
from run import validated_binary


class IsolationTests(unittest.TestCase):
    def setUp(self):
        parent = ROOT / 'build/verification/ia_compact_units'
        parent.mkdir(parents=True, exist_ok=True)
        work = tempfile.TemporaryDirectory(dir=parent)
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)

    def test_output_is_unique_and_separate_from_inputs(self):
        source = self.root / 'input'
        source.mkdir()
        target = self.root / 'output'
        first = allocate_output(target, [source])
        marker = first / 'retained'
        marker.write_text('original')
        second = allocate_output(target, [source])
        self.assertNotEqual(first, second)
        self.assertEqual(marker.read_text(), 'original')
        for overlap in (source, source / 'nested', self.root):
            with self.assertRaises(ValueError):
                allocate_output(overlap, [source])

    def test_reuse_requires_complete_unchanged_inputs(self):
        build = self.root / 'sim'
        (build / 'obj').mkdir(parents=True)
        snapshot = build / 'source_inputs/rtl'
        snapshot.mkdir(parents=True)
        binary = build / 'obj/Vtb_conv_npu'
        binary.write_bytes(b'binary')
        source = snapshot / 'source.sv'
        source.write_bytes(b'module test; endmodule')
        hashes = {'rtl/source.sv': hashlib.sha256(source.read_bytes()).hexdigest()}
        metadata = {'returncode': 0, 'sources_unchanged_during_build': True,
                    'source_sha256': hashes, 'binary_sha256': hashlib.sha256(binary.read_bytes()).hexdigest()}
        (build / 'build.json').write_text(json.dumps(metadata))
        inventory = build / 'source_inputs.json'
        inventory.write_text(json.dumps(hashes))
        self.assertEqual(validated_binary(build)[0], binary)
        source.write_bytes(b'modified')
        with self.assertRaises(ValueError):
            validated_binary(build)
        source.write_bytes(b'module test; endmodule')
        metadata['source_sha256'] = {}
        (build / 'build.json').write_text(json.dumps(metadata))
        inventory.write_text('{}')
        with self.assertRaises(ValueError):
            validated_binary(build)


if __name__ == '__main__':
    unittest.main()
