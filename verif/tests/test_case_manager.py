#!/usr/bin/env python3
"""检查用例管理的清单、结果和输出目录约束。"""
import importlib.util
import contextlib
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("case_manager", ROOT / "verif/case_manager.py")
manager = importlib.util.module_from_spec(spec)
spec.loader.exec_module(manager)


class CaseManagerTest(unittest.TestCase):
    def test_catalog_and_inventory(self):
        cases = manager.load_cases()
        self.assertIn("dma.abort", cases)
        found = manager.inventory(cases)
        indexed = {item['path']: item for item in found}
        self.assertTrue(indexed['verif/vector/s16/test_sources.py']['registered'])
        self.assertIn('vector.s16_sources', manager.describe('verif/vector/s16/test_sources.py', cases)['case_ids'])
        self.assertTrue(indexed['verif/capacity/unit/test_backend_selection.py']['registered'])
        self.assertIn('capacity.unit_suite', manager.describe('verif/capacity/unit/test_backend_selection.py', cases)['case_ids'])
        self.assertTrue(indexed['verif/fpga/mapping/test_direct_connections.py']['registered'])
        self.assertIn('fpga.direct_connections', manager.describe('verif/fpga/mapping/test_direct_connections.py', cases)['case_ids'])
        self.assertTrue(any(item["path"] == "verif/dma/window/run_four_state.py" and item["registered"] for item in found))
        self.assertTrue(any(not item["registered"] for item in found))
        details = manager.describe("verif/dma/window/run_four_state.py", cases)
        self.assertIn("--bus-width", details["declared_options"])
        self.assertIn("dma.shared", details["case_ids"])
        with self.assertRaises(ValueError):
            manager.describe("rtl/npu/top/npu_top.sv", cases)

    def test_unknown_case_and_source_output_rejected(self):
        script = ROOT / "verif/case_manager.py"
        for arguments in (["run", "unknown"], ["run", "dma.shared", "--out", str(ROOT / "test/forbidden_case")],
                          ["run", "vector.driver", "--seed", "7"],
                          ["run", "vector.driver", "--verilator", "/tmp/verilator"],
                          ["run", "tflm.prepared_lifecycle"],
                          ["run", "tflm.prepared_lifecycle", "--input", "sim=/tmp", "--input", "sim=/tmp"],
                          ["run", "vector.driver", "--input", "sim=/tmp"]):
            result = subprocess.run([sys.executable, str(script), *arguments], capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
        self.assertFalse((ROOT / "test/forbidden_case").exists())

    def test_success_failure_and_unique_output(self):
        base = ROOT / "build/verification/case_manager_tests"
        base.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=base) as temporary:
            out = Path(temporary)
            runner = out / "runner.py"
            runner.write_text("import os, pathlib, sys\npathlib.Path('cwd.txt').write_text(os.getcwd())\nprint('PASS')\nsys.exit(int(sys.argv[1]))\n")
            old_root, old_catalog = manager.ROOT, manager.CATALOG
            self.addCleanup(setattr, manager, "ROOT", old_root)
            self.addCleanup(setattr, manager, "CATALOG", old_catalog)
            manager.ROOT = out
            manager.CATALOG = out / "cases.json"
            manager.CATALOG.write_text("{}")
            case = {"id": "test.stub", "group": "test", "runner": "runner.py", "arguments": ["0"], "timeout": 10}
            args = type("Args", (), {"out": out, "seed": 1, "bus_width": 64, "verilator": "verilator"})()
            self.assertEqual(manager.execute(case, args), 0)
            case["arguments"] = ["1"]
            self.assertEqual(manager.execute(case, args), 1)
            results = sorted(out.glob("test.stub-*/result.json"))
            self.assertEqual(len(results), 2)
            records = [json.loads(path.read_text()) for path in results]
            self.assertEqual(sorted(record["passed"] for record in records), [False, True])
            for path in results:
                self.assertEqual((path.parent / "cwd.txt").read_text(), str(path.parent))
            text = io.StringIO()
            with mock.patch.object(sys, 'argv', ['case_manager.py', 'results', '--out', str(out), '--case', 'test.stub']), \
                    mock.patch.object(manager, 'load_cases', return_value={}), contextlib.redirect_stdout(text):
                self.assertEqual(manager.main(), 0)
            self.assertEqual(len(json.loads(text.getvalue())), 2)

    def test_timeout_is_recorded(self):
        base = ROOT / "build/verification/case_manager_tests"
        base.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=base) as temporary:
            out = Path(temporary)
            (out / "runner.py").write_text("import time\ntime.sleep(30)\n")
            old_root, old_catalog = manager.ROOT, manager.CATALOG
            self.addCleanup(setattr, manager, "ROOT", old_root)
            self.addCleanup(setattr, manager, "CATALOG", old_catalog)
            manager.ROOT, manager.CATALOG = out, out / "cases.json"
            manager.CATALOG.write_text("{}")
            case = {"id": "test.timeout", "group": "test", "runner": "runner.py", "arguments": [], "timeout": 1}
            args = type("Args", (), {"out": out, "seed": None, "bus_width": None, "verilator": None})()
            self.assertEqual(manager.execute(case, args), 1)
            result = json.loads(next(out.glob("test.timeout-*/result.json")).read_text())
            self.assertTrue(result["timeout"])
            self.assertFalse(result["passed"])

    def test_catalog_rejects_duplicate_output_parameter(self):
        base = ROOT / "build/verification/case_manager_tests"
        base.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=base) as temporary:
            catalog = Path(temporary) / "cases.json"
            catalog.write_text(json.dumps({"version": 1, "cases": [{"id": "bad", "group": "test",
                "runner": "verif/dma/abort/run.py", "arguments": ["--out", "{out}", "--out=/tmp/x"], "timeout": 1}]}))
            old_catalog = manager.CATALOG
            self.addCleanup(setattr, manager, "CATALOG", old_catalog)
            manager.CATALOG = catalog
            with self.assertRaises(ValueError):
                manager.load_cases()
            catalog.write_text(json.dumps({"version": 1, "cases": [{"id": "bad", "group": "test",
                "runner": "verif/dma/abort/run.py", "inputs": {"out": "directory"},
                "arguments": ["--out", "{out}"], "timeout": 1}]}))
            with self.assertRaises(ValueError):
                manager.load_cases()
            catalog.write_text(json.dumps({"version": 1, "cases": [{"id": "bad", "group": "test",
                "runner": "external/driver_test_paths.py", "arguments": ["--out", "{out}"], "timeout": 1}]}))
            with self.assertRaises(ValueError):
                manager.load_cases()

    def test_named_input_is_passed_and_recorded(self):
        base = ROOT / 'build/verification/case_manager_tests'
        base.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=base) as temporary:
            directory = Path(temporary)
            runner = directory / 'runner.py'
            runner.write_text('import sys\nprint(sys.argv[1])\n')
            case = {'id': 'test.inputs', 'group': 'test', 'runner': str(runner),
                    'arguments': ['{sim}'], 'inputs': {'sim': 'directory'}, 'timeout': 5}
            argv = ['case_manager.py', 'run', 'test.inputs', '--input', f'sim={directory}', '--out', str(directory)]
            with mock.patch.object(sys, 'argv', argv), mock.patch.object(manager, 'load_cases', return_value={'test.inputs': case}):
                self.assertEqual(manager.main(), 0)
            record = json.loads(next(directory.glob('test.inputs-*/result.json')).read_text())
            self.assertEqual(record['parameters']['sim'], str(directory.resolve()))
            self.assertIn(str(directory.resolve()), Path(record['output_directory'], 'run.log').read_text())


if __name__ == "__main__":
    unittest.main()
