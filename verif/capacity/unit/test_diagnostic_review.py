#!/usr/bin/env python3
"""Check precise diagnostic reviews and configuration binding."""
import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'verif/capacity'))
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory
import diagnostic_review
from diagnostics import scope_sha256


class DiagnosticReviewTest(unittest.TestCase):
    def test_exact_header_source_and_configuration(self):
        parent = resolve_build_directory(ROOT / 'build/verification/capacity/diagnostics')
        parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=parent) as temporary:
            out = Path(temporary)
            source = out / 'source.sv'
            source.write_text('module source; endmodule\n')
            backend = out / 'verilator_bin'
            backend.write_text('backend')
            checksum = hashlib.sha256(source.read_bytes()).hexdigest()
            backend_checksum = hashlib.sha256(backend.read_bytes()).hexdigest()
            tool = diagnostic_review.tool_identity(source, 'verilator test')
            relative = str(source.relative_to(ROOT))
            log = out / 'build.log'
            log.write_text(f'%Warning-PINMISSING: {source}:1:3: Cell has missing pin: x\n')
            manifest = out / 'review.json'
            manifest.write_text('{"profiles": []}')
            command = [str(source), '--top-module', 'example']
            inputs = {relative: checksum}
            with mock.patch.object(diagnostic_review, 'MANIFEST', manifest):
                with self.assertRaises(RuntimeError):
                    diagnostic_review.check(log, command, tool, inputs, 'example', out)
                scope = {'top':'example', 'simulator_kind':'verilator', 'simulator_sha256':checksum,
                         'verilator_backend_sha256':backend_checksum, 'simulator_version':'verilator test', 'testbench_sha256':None,
                         'parameters':command[1:], 'source_sha256':inputs}
                summary = {key:scope[key] for key in ('top','simulator_kind','simulator_sha256',
                                                      'testbench_sha256','parameters')}
                warning = {'code':'PINMISSING','file':relative,'line':1,'column':3,
                           'message':'Cell has missing pin: x','source_sha256':checksum,'reason':'Reviewed test case'}
                manifest.write_text(json.dumps({'profiles':[{'name':'test','scope_sha256':scope_sha256(scope),
                    'scope_summary':summary, 'warnings':[warning]}]}))
                result = diagnostic_review.check(log, command, tool, inputs, 'example', out)
                self.assertEqual(result['profile'], 'test')
                with self.assertRaises(RuntimeError):
                    diagnostic_review.check(log, command, dict(tool,version='different version'), inputs, 'example', out)
                log.write_text(f'%Warning-PINMISSING: {source}:1:4: Cell has missing pin: x\n')
                with self.assertRaises(RuntimeError):
                    diagnostic_review.check(log, command, tool, inputs, 'example', out)
                log.write_text(f'%Warning-PINMISSING: {source}:1:3: Cell has missing pin: x\n')
                source.write_text('changed\n')
                with self.assertRaises(ValueError):
                    diagnostic_review.check(log, command, tool, inputs, 'example', out)

    def test_tool_selection_environment_is_sanitized(self):
        original = {name: 'unsafe' for name in diagnostic_review.TOOL_OVERRIDES}
        original['PATH'] = '/some/path'
        result = diagnostic_review.tool_environment(original)
        self.assertEqual(result['VERILATOR_BIN'], 'verilator_bin')
        self.assertEqual(result['PATH'], '/some/path')
        for name in diagnostic_review.TOOL_OVERRIDES:
            if name != 'VERILATOR_BIN':
                self.assertNotIn(name, result)
        self.assertEqual(original['VERILATOR_BIN'], 'unsafe')

    def test_backend_mutation_is_rejected(self):
        parent = resolve_build_directory(ROOT / 'build/verification/capacity/diagnostics')
        parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=parent) as temporary:
            root = Path(temporary)
            frontend, backend = root / 'verilator', root / 'verilator_bin'
            frontend.write_text('frontend')
            backend.write_text('backend')
            identity = diagnostic_review.tool_identity(frontend, 'test')
            diagnostic_review.verify_tool(identity)
            backend.write_text('changed')
            with self.assertRaises(ValueError):
                diagnostic_review.verify_tool(identity)

    def test_missing_or_same_backend_is_rejected(self):
        parent = resolve_build_directory(ROOT / 'build/verification/capacity/diagnostics')
        parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=parent) as temporary:
            frontend = Path(temporary) / 'verilator'
            frontend.write_text('frontend')
            with self.assertRaises(FileNotFoundError):
                diagnostic_review.tool_identity(frontend, 'test')
            (frontend.parent / 'verilator_bin').symlink_to(frontend)
            with self.assertRaises(ValueError):
                diagnostic_review.tool_identity(frontend, 'test')


if __name__ == '__main__':
    unittest.main()
