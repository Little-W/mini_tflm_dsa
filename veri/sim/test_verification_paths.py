#!/usr/bin/env python3
"""检查标准验证入口的工作目录、源文件解析及生成文件位置。"""
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True
from verification_paths import ROOT, SIM_SOURCE, output_path, remove_outputs, resolve_filelist
from unittest.mock import patch


class VerificationPathsTest(unittest.TestCase):
    def setUp(self):
        parent = ROOT / "build/verification/uvm/unit_tests"
        parent.mkdir(parents=True, exist_ok=True)
        self.temporary = tempfile.TemporaryDirectory(dir=parent)
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1",
                        UVM_BUILD_ROOT=str(self.root / "uvm"))

    def command(self, args, cwd=None):
        result = subprocess.run(args, cwd=cwd or self.root, env=self.env,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                text=True, timeout=60)
        self.assertEqual(result.returncode, 0, result.stdout)
        return result.stdout

    def test_nested_filelists(self):
        (self.root / "lists").mkdir()
        (self.root / "top.f").write_text("+incdir+include+other\n-f lists/child.f\n-F lists/local.f\n")
        (self.root / "lists/child.f").write_text("root.sv\n-f lists/deep.f\n")
        (self.root / "lists/deep.f").write_text("+define+KEEP=1\n-v library.v\n")
        (self.root / "lists/local.f").write_text("+incdir+headers\nlocal.sv\n")
        options, deps = resolve_filelist(self.root / "top.f", self.root)
        self.assertEqual(options[0], f"+incdir+{self.root}/include+{self.root}/other")
        self.assertIn(str(self.root / "root.sv"), options)
        self.assertIn(str(self.root / "lists/local.sv"), options)
        self.assertIn(f"+incdir+{self.root}/lists/headers", options)
        self.assertIn(self.root / "lists/deep.f", deps)
        self.assertIn("+define+KEEP=1", options)

    def test_filelist_cycle(self):
        (self.root / "cycle.f").write_text("-f cycle.f\n")
        with self.assertRaises(ValueError):
            resolve_filelist(self.root / "cycle.f", self.root)

    def test_spaced_filelist_paths(self):
        source = self.root / "source with spaces"
        source.mkdir()
        (source / "unit file.sv").write_text("module fixture; endmodule\n")
        nested = source / "nested list.f"
        nested.write_text(f'"{source / "unit file.sv"}"\n')
        top = self.root / "top.f"
        top.write_text(f'"+incdir+{source}"\n-f "{nested}"\n')
        output = self.root / "absolute.f"
        self.command([sys.executable, "-B", str(SIM_SOURCE / "verification_paths.py"),
                      "filelist", str(top), "--output", str(output)])
        self.assertEqual(shlex.split(output.read_text()),
                         [f"+incdir+{source}", str(source / "unit file.sv")])

    @unittest.skipUnless(shutil.which("iverilog") and shutil.which("vvp"), "需要 Icarus Verilog")
    def test_iverilog_filelist(self):
        source = self.root / "source"
        source.mkdir()
        (source / "value.svh").write_text('`define EXPECTED 8\'h2a\n')
        data = source / "reference.mem"
        data.write_text("2a\n")
        (source / "fixture.sv").write_text('`include "value.svh"\nmodule fixture;\nreg [7:0] memory [0:0];\ninitial begin\n'
            + f'$readmemh("{data}", memory);\n'
            + 'if (memory[0] !== `EXPECTED) $fatal(1, "data mismatch");\n$display("[PATH_TEST] PASS");\n$finish;\nend\nendmodule\n')
        (source / "nested.f").write_text("fixture.sv\n")
        (source / "top.f").write_text("+incdir+.\n-f nested.f\n")
        output = self.root / "absolute.f"
        self.command([sys.executable, "-B", str(SIM_SOURCE / "verification_paths.py"),
                      "filelist", str(source / "top.f"), "--base", str(source), "--output", str(output)])
        run = self.root / "simulation"
        run.mkdir()
        self.command(["iverilog", "-g2012", "-f", str(output), "-o", "fixture.vvp"], cwd=run)
        self.assertIn("[PATH_TEST] PASS", self.command(["vvp", "fixture.vvp"], cwd=run))

    def test_repository_sources(self):
        for mode in ("axil", "axi_soc"):
            options, deps = resolve_filelist(ROOT / f"veri/flist/tb_{mode}.f", SIM_SOURCE)
            self.assertTrue(all(path.is_file() for path in deps), [str(p) for p in deps if not p.is_file()])
            self.assertIn(str(ROOT / "verif/support/models/soc_axi_ram.sv"), options)
            self.assertFalse(any(option.startswith("-f") for option in options))

    def test_tflm_make_contract(self):
        output = self.command(["make", "-n", "-C", str(SIM_SOURCE), "tflm_soc_c",
                               "DUT_MODE=axi_soc", "SOC_APP=tflm"])
        root = Path(self.env["UVM_BUILD_ROOT"])
        self.assertIn(f"BUILD_DIR={root}/tflm/", output)
        self.assertIn(f"TENSORFLOW_ROOT={ROOT}/drivers/tflm/tflm/tflite-micro/", output)
        self.assertIn(f"NMSIS_NN_ROOT={ROOT}/drivers/tflm/NMSIS/NN", output)
        self.assertIn("/libtflite-micro.a", output)
        self.assertNotIn(f"-C {ROOT}/drivers/tflm/tflm", output)

    def test_make_tool_working_directory(self):
        compiler = self.root / "vcs_stub.py"
        compiler.write_text('''#!/usr/bin/env python3
import json, os, pathlib, shlex, sys
args = sys.argv[1:]
cwd = pathlib.Path.cwd()
assert cwd == pathlib.Path(os.environ["UVM_BUILD_ROOT"]) / "work"
assert pathlib.Path(os.environ["TMPDIR"]).is_relative_to(pathlib.Path(os.environ["UVM_BUILD_ROOT"]))
flist = pathlib.Path(args[args.index("-f") + 1])
assert flist.is_absolute()
for line in shlex.split(flist.read_text()):
    if not line.startswith(("+", "-")):
        assert pathlib.Path(line).is_file(), line
pathlib.Path("compiler_side_effect").write_text(str(cwd))
pathlib.Path("csrc").mkdir(exist_ok=True)
pathlib.Path("simv.daidir").mkdir(exist_ok=True)
target = pathlib.Path(args[args.index("-o") + 1])
target.write_text("#!/usr/bin/env python3\\nfrom pathlib import Path\\nPath('simulator_side_effect').write_text(str(Path.cwd()))\\nprint('UVM_ERROR : 0\\\\nUVM_FATAL : 0\\\\n[TEST_RESULT] TEST PASS')\\n")
target.chmod(0o755)
''')
        compiler.chmod(0o755)
        spaced = self.root / "source with spaces"
        spaced.mkdir()
        (spaced / "fixture.sv").write_text("module fixture; endmodule\n")
        (spaced / "nested.f").write_text(f'"{spaced / "fixture.sv"}"\n')
        filelist = self.root / "fixture.f"
        filelist.write_text(f'"+incdir+{spaced}"\n-f "{spaced / "nested.f"}"\n')
        self.command(["make", "-C", str(SIM_SOURCE), "sim", f"VCS={compiler}",
                      f"FILELIST={filelist}", "SIMV=simv_fixture", "SIM_LAUNCHER=", "DUMPOPTS=0"])
        work = Path(self.env["UVM_BUILD_ROOT"]) / "work"
        self.assertEqual((work / "compiler_side_effect").read_text(), str(work))
        self.assertEqual((work / "simulator_side_effect").read_text(), str(work))
        self.assertTrue((work / "main_extram.mem").is_file())
        self.assertTrue((work / "runs/axil/runtime/ai_mem_gen_smoke_test/seed_1/sim.log").is_file())

    def test_runner_working_directories(self):
        binary = self.root / "bin"
        binary.mkdir()
        make = binary / "make"
        make.write_text('''#!/usr/bin/env python3
import json, os, pathlib, sys
cwd = pathlib.Path.cwd()
assert cwd == pathlib.Path(os.environ["UVM_BUILD_ROOT"]) / "work"
assert sys.argv[1] == "-f" and pathlib.Path(sys.argv[2]).is_absolute()
with pathlib.Path(os.environ["CALL_RECORD"]).open("a") as output:
    output.write(json.dumps({"cwd": str(cwd), "args": sys.argv[1:]}) + "\\n")
for arg in sys.argv:
    if arg.startswith("SOC_CASE_DIR="):
        path = pathlib.Path(arg.split("=", 1)[1])
        assert path.is_absolute() and path.is_relative_to(pathlib.Path(os.environ["UVM_BUILD_ROOT"]))
        path.mkdir(parents=True, exist_ok=True)
        (path / "generated.mem").write_text("00000000\\n")
print("UVM_ERROR : 0\\nUVM_FATAL : 0\\n[TEST_RESULT] TEST PASS\\nsoc_finish asserted after 10 cycles")
''')
        make.chmod(0o755)
        self.env["PATH"] = str(binary) + os.pathsep + self.env["PATH"]
        self.env["CALL_RECORD"] = str(self.root / "calls.jsonl")
        self.command([sys.executable, "-B", str(SIM_SOURCE / "run_axi_soc_c_regression.py"), "--iterations", "1"])
        self.command([sys.executable, "-B", str(SIM_SOURCE / "run_axi_soc_perf_sweep.py"), "--dataflow-modes", "0", "--dims", "16x16x16"])
        plan = self.root / "plan.json"
        plan.write_text(json.dumps({"tests": [{"name": "directory_test", "vars": {"DUT_MODE": "axil"}}]}))
        self.command([sys.executable, "-B", str(SIM_SOURCE / "run_coverage_plan.py"), "--plan", str(plan), "--skip-report"])
        calls = [json.loads(line) for line in (self.root / "calls.jsonl").read_text().splitlines()]
        self.assertGreaterEqual(len(calls), 6)
        work = Path(self.env["UVM_BUILD_ROOT"]) / "work"
        self.assertTrue((work / "runs/axi_soc_c_regression/summary.txt").is_file())
        self.assertTrue((work / "runs/axi_soc_perf_sweep/perf.csv").is_file())
        result = json.loads((work / "runs/coverage/coverage_plan_results.json").read_text())
        self.assertTrue(result["coverage_plan_passed"])

    def test_reject_source_output(self):
        result = subprocess.run(["make", "-C", str(SIM_SOURCE), "-n", "com", "OUT_DIR=../outside"],
                                env=self.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        # 构建目录内部的相对路径有效，源码绝对路径必须拒绝。
        self.assertEqual(result.returncode, 0, result.stdout)
        for variable in ("OUT_DIR", "COV_ROOT", "TFLM_BUILD_DIR", "TFLM_HOST_BUILD_DIR"):
            with self.subTest(variable=variable):
                result = subprocess.run(["make", "-C", str(SIM_SOURCE), "-n", "com", f"{variable}={SIM_SOURCE}/runs"],
                                        env=self.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.assertNotEqual(result.returncode, 0)

    def test_suite_root_rejects_archive(self):
        result = subprocess.run(["make", "-C", str(SIM_SOURCE), "clean",
                                 f"UVM_BUILD_ROOT={ROOT / 'build/archive'}"],
                                env=self.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.assertNotEqual(result.returncode, 0)

    def test_cleanup_is_confined_to_suite(self):
        suite = self.root / "uvm"
        suite.mkdir()
        work = suite / "work"
        work.mkdir()
        output = work / "runs"
        output.mkdir()
        (output / "log").write_text("test output\n")
        with patch.dict(os.environ, self.env):
            for protected in (ROOT / "build", self.root, suite, work, SIM_SOURCE):
                with self.subTest(path=protected), self.assertRaises(ValueError):
                    remove_outputs([protected])
            remove_outputs([output])
        self.assertFalse(output.exists())
        self.assertTrue(work.exists())

    def test_output_symlink_is_rejected(self):
        escaped = self.root / "escaped.log"
        escaped.symlink_to(SIM_SOURCE / "Makefile")
        with self.assertRaises(ValueError):
            output_path(escaped)

    def test_make_cleanup_guards(self):
        outside = self.root / "archive"
        outside.mkdir()
        sentinel = outside / "simv_saved"
        sentinel.write_text("retained\n")
        for target, assignment in (("cov_clean", f"COV_ROOT={outside}"),
                                   ("cov_clean", f"COV_ROOT={ROOT / 'build'}"),
                                   ("force_com", f"SIMV={ROOT / 'build'}"),
                                   ("force_com", f"SIMV={sentinel}")):
            result = subprocess.run(["make", "-C", str(SIM_SOURCE), target, assignment],
                                    env=self.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=20)
            self.assertNotEqual(result.returncode, 0, result.stdout)
            self.assertEqual(sentinel.read_text(), "retained\n")
        work = Path(self.env["UVM_BUILD_ROOT"]) / "work"
        (work / "simv_fixture").write_text("generated\n")
        (work / "user_reference").write_text("retained\n")
        self.command(["make", "-C", str(SIM_SOURCE), "clean"])
        self.assertFalse((work / "simv_fixture").exists())
        self.assertTrue((work / "user_reference").exists())


if __name__ == "__main__":
    from test_build_paths import BuildPathsTest
    unittest.main()
