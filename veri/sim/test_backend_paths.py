#!/usr/bin/env python3
"""检查 Python RTL 后端构建入口的输出位置与工具工作目录。"""
import contextlib
import io
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.dont_write_bytecode = True
from build_paths import ROOT


class BackendPathsTest(unittest.TestCase):
    def setUp(self):
        base = ROOT / "build/verification/uvm/backend_unit_tests"
        base.mkdir(parents=True, exist_ok=True)
        temporary = tempfile.TemporaryDirectory(dir=base)
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.builder = ROOT / "veri/python_model/build_backend.py"

    def test_default_directory(self):
        module = runpy.run_path(str(self.builder))
        self.assertEqual(module["DEFAULT_OUTPUT_ROOT"], ROOT / "build/python_model")

    def test_backend_commands_use_build_directory(self):
        runtime = self.root / "runtime"
        (runtime / "include").mkdir(parents=True)
        (runtime / "include/verilated.h").write_text("// 测试输入\n")
        calls = []

        def verify(args, kwargs):
            cwd = Path(kwargs["cwd"])
            self.assertTrue(cwd.is_relative_to(self.root))
            self.assertTrue(Path(kwargs["env"]["TMPDIR"]).is_relative_to(cwd))
            self.assertEqual(kwargs["env"]["PYTHONDONTWRITEBYTECODE"], "1")
            calls.append((args, cwd))
            return cwd

        def run(args, **kwargs):
            cwd = verify(args, kwargs)
            (cwd / "tool_side_effect").write_text(str(cwd))
            if args[0] == "make":
                (cwd / "VNpuPython__ALL.a").write_bytes(b"archive")
                if "rtl_reference" in args:
                    ref = Path(args[args.index("-C") + 1])
                    ref.mkdir(parents=True, exist_ok=True)
                    (ref / "rtl_reference").write_bytes(b"reference")
            elif "--binary" in args:
                ref = Path(args[args.index("--Mdir") + 1])
                ref.mkdir()
                (ref / "rtl_reference").write_bytes(b"reference")
            elif "-o" in args:
                Path(args[args.index("-o") + 1]).write_bytes(b"binary")
            version_output = "Verilator 5.054 2026-11-01 rev v5.054\n" if "--version" in args else ""
            return subprocess.CompletedProcess(args, 0, stdout=version_output, stderr="")

        def check_output(args, **kwargs):
            verify(args, kwargs)
            return f"VERILATOR_ROOT = {runtime}\n" if "-V" in args else "test-tool 1.0\n"

        argv = [str(self.builder), "--output-root", str(self.root / "model"), "--reference", "--jobs", "1"]
        with patch.object(sys, "argv", argv), patch("subprocess.run", side_effect=run), \
                patch("subprocess.check_output", side_effect=check_output), contextlib.redirect_stdout(io.StringIO()):
            runpy.run_path(str(self.builder), run_name="__main__")
        manifests = list((self.root / "model/backends").glob("*/manifest.json"))
        self.assertEqual(len(manifests), 1)
        self.assertGreaterEqual(len(calls), 10)
        verilator = next(args for args, _ in calls if "--cc" in args)
        self.assertIn(str(ROOT / "rtl/common/memory/pseudo_dual_port_ram.v"), verilator)

    def test_wrappers_reject_source_outputs(self):
        for script in (self.builder, ROOT / "veri/pcr_model/build_measured_backend.py"):
            result = subprocess.run([sys.executable, "-B", str(script), "--output-root", str(ROOT / "veri"), "--print-config"],
                                    cwd=self.root, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                    env=dict(os.environ, PYTHONDONTWRITEBYTECODE="1"), timeout=20)
            self.assertNotEqual(result.returncode, 0, result.stdout)

    def test_runtime_finds_standard_directory(self):
        module = runpy.run_path(str(ROOT / "veri/python_model/runtime.py"))
        function = module["available_backends"]
        function.__globals__["ROOT"] = self.root
        function.__globals__["HERE"] = self.root / "veri/python_model"
        backend = self.root / "build/python_model/backends/example"
        backend.mkdir(parents=True)
        (backend / "manifest.json").write_text("{}\n")
        (backend / "rtl_server").write_bytes(b"example")
        self.assertEqual(function(), [backend])


if __name__ == "__main__":
    unittest.main()
