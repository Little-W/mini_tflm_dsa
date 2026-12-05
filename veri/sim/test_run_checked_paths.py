#!/usr/bin/env python3
"""检查仿真包装器的工作目录、路径限制与通过条件。"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True
from build_paths import ROOT


class RunCheckedPathsTest(unittest.TestCase):
    def setUp(self):
        base = ROOT / "build/verification/uvm/checked_unit_tests"
        base.mkdir(parents=True, exist_ok=True)
        temporary = tempfile.TemporaryDirectory(dir=base)
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.runner = ROOT / "veri/sim/run_checked.py"
        self.env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")

    def run_checked(self, args, command):
        return subprocess.run([sys.executable, "-B", str(self.runner), *args, "--", *command],
                              cwd=self.root, env=self.env, capture_output=True, text=True, timeout=20)

    def test_default_directory_and_arguments(self):
        script = self.root / "tool.py"
        script.write_text("import json, os, pathlib, sys\n"
                          "pathlib.Path('tool.json').write_text(json.dumps([str(pathlib.Path.cwd()),os.environ['TMPDIR'],sys.argv[1:]]))\n"
                          "print('[TEST] PASS')\n")
        log = self.root / "output/run.log"
        arguments = ["relative/input.mem", "+DATA=unchanged value"]
        result = self.run_checked(["--log", str(log), "--pass", "[TEST] PASS"],
                                  [sys.executable, str(script), *arguments])
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        record = json.loads((log.parent / "tool.json").read_text())
        self.assertEqual(record, [str(log.parent), str(log.parent / "tmp"), arguments])

    def test_explicit_directory_and_uvm_check(self):
        work = self.root / "work"
        for errors, expected in ((0, 0), (1, 1)):
            result = self.run_checked(["--log", str(self.root / "run.log"), "--cwd", str(work), "--uvm"],
                                      [sys.executable, "-c", f"print('UVM_ERROR : {errors}\\nUVM_FATAL : 0')"])
            self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
        result = self.run_checked(["--log", str(self.root / "run.log"), "--pass", "PASS"],
                                  [sys.executable, "-c", "print('PASS'); raise SystemExit(2)"])
        self.assertEqual(result.returncode, 1)

    def test_source_paths_are_rejected(self):
        for args in (["--log", str(ROOT / "veri/sim/rejected.log"), "--pass", "PASS"],
                     ["--log", str(self.root / "run.log"), "--cwd", str(ROOT / "veri"), "--pass", "PASS"]):
            result = self.run_checked(args, [sys.executable, "-c", "print('PASS')"])
            self.assertNotEqual(result.returncode, 0)


if __name__ == "__main__":
    unittest.main()
