"""验证实际系统内存输出的字节顺序、边界和文件长度。"""
from pathlib import Path
import argparse
import json
import shutil
import subprocess
import sys
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
sys.path.insert(0, str(ROOT / 'verif/performance/support/gemmini_comparison'))
from build_paths import resolve_build_directory, tool_environment
from run_storage_operators import output_tensor_dump


class OperatorOutputDumpTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        source = cls.root / "tb.sv"
        source.write_text("""
module memory;
    logic [31:0] mem[4];
endmodule
module tb;
    localparam int WORDS=4;
    memory u_mem();
""" + output_tensor_dump() + """
    initial begin
        u_mem.mem[0]=32'h8000ff7f;
        u_mem.mem[1]=32'h010a0d00;
        u_mem.mem[2]=32'hfe42ccaa;
        u_mem.mem[3]=32'hf0f1f2f3;
        write_output_tensor();
        $finish;
    end
endmodule
""")
        result = subprocess.run([cls.verilator, "--binary", "--assert", "-Wno-fatal",
                                 "--top-module", "tb", "--Mdir", str(cls.root / "obj"),
                                 "-j", "1", str(source)], cwd=cls.root, env=cls.env,
                                capture_output=True, text=True, timeout=120)
        (cls.root / 'compile.log').write_text(result.stdout + result.stderr)
        if result.returncode:
            raise RuntimeError(result.stdout + result.stderr)
        cls.binary = cls.root / "obj/Vtb"

    def simulate(self, base, count):
        type(self).simulations += 1
        target = self.root / "output.bin"
        result = subprocess.run([str(self.binary), "+OUTPUT_DUMP=" + str(target),
                                 f"+OUTPUT_BASE={base:x}", f"+OUTPUT_BYTES={count}"],
                                cwd=self.root, env=self.env, capture_output=True, text=True, timeout=15)
        return result, target

    def test_all_byte_values_keep_little_endian_word_order(self):
        result, target = self.simulate(0, 16)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(target.read_bytes(), bytes.fromhex("7fff0080000d0a01aacc42fef3f2f1f0"))

    def test_unaligned_range_crosses_word_boundaries(self):
        result, target = self.simulate(3, 7)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(target.read_bytes(), bytes.fromhex("80000d0a01aacc"))

    def test_empty_range_creates_empty_output(self):
        result, target = self.simulate(16, 0)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(target.read_bytes(), b"")

    def test_range_beyond_memory_is_rejected(self):
        result, unused = self.simulate(15, 2)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Output tensor exceeds system memory", result.stdout + result.stderr)

    def test_integer_wrap_is_rejected(self):
        result, unused = self.simulate(0xffffffff, 2)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Output tensor exceeds system memory", result.stdout + result.stderr)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--verilator', default='verilator')
    args = parser.parse_args()
    out = resolve_build_directory(args.out)
    if out == (ROOT / 'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
        parser.error('--out must be an empty subdirectory of build')
    executable = shutil.which(args.verilator)
    if not executable:
        parser.error(f'Verilator not found: {args.verilator}')
    out.mkdir(parents=True, exist_ok=True)
    OperatorOutputDumpTest.root = out
    OperatorOutputDumpTest.env = tool_environment(out)
    OperatorOutputDumpTest.verilator = str(Path(executable).resolve())
    OperatorOutputDumpTest.simulations = 0
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(OperatorOutputDumpTest)
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    passed = result.wasSuccessful() and result.testsRun == 5 and OperatorOutputDumpTest.simulations == 5
    summary = {'passed': passed, 'tests_run': result.testsRun, 'expected_tests': 5,
               'simulations': OperatorOutputDumpTest.simulations, 'expected_simulations': 5}
    (out / 'summary.json').write_text(json.dumps(summary, indent=2) + '\n')
    print(json.dumps(summary), flush=True)
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
