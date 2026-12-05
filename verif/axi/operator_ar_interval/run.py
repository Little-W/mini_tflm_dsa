"""验证读地址间隔限制、默认逐周期接受和两侧握手一致性。"""
from pathlib import Path
import argparse
import json
import re
import shutil
import subprocess
import sys
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
sys.path.insert(0, str(ROOT / 'verif/performance/support/gemmini_comparison'))
from build_paths import resolve_build_directory, tool_environment
from run_storage_operators import ar_interval_monitor


class OperatorAddressIntervalTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        root = cls.root
        source = root / "tb.sv"
        source.write_text("""
module tb;
    logic clk = 0, rst_n = 0, arvalid = 1, arready;
    bit stall_memory;
    integer drive_cycle = 0;
    always #1 clk = !clk;
""" + ar_interval_monitor() + """
    assign memory_arready = !stall_memory || (drive_cycle % 3 != 1);
    initial begin
        stall_memory = $test$plusargs("STALL_MEMORY");
        repeat (2) @(negedge clk);
        rst_n = 1;
        for (drive_cycle = 0; drive_cycle < 12; drive_cycle++) @(negedge clk);
        $finish;
    end
    always @(posedge clk) if (rst_n && arvalid && arready)
        $display("ACCEPT cycle=%0d", drive_cycle);
endmodule
""")
        command = [cls.verilator, "--binary", "--timing", "--assert", "-Wno-fatal",
                   "--top-module", "tb", "--Mdir", str(root / "obj"),
                   "-j", "1", str(source)]
        result = subprocess.run(command, cwd=root, env=cls.env, capture_output=True, text=True, timeout=120)
        (root / 'compile.log').write_text(result.stdout + result.stderr)
        if result.returncode:
            raise RuntimeError(result.stdout + result.stderr)
        cls.binary = root / "obj/Vtb"

    def simulate(self, *arguments):
        type(self).simulations += 1
        result = subprocess.run([str(self.binary), *arguments], capture_output=True,
                                cwd=self.root, env=self.env, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        cycles = [int(value) for value in re.findall(r"ACCEPT cycle=(\d+)", result.stdout)]
        match = re.search(r"COMMON_AR_INTERVAL minimum=(\d+) required=(\d+) accepted=(\d+)",
                          result.stdout)
        self.assertIsNotNone(match, result.stdout)
        minimum, required, accepted = map(int, match.groups())
        self.assertEqual(accepted, len(cycles))
        self.assertEqual(minimum, min(b - a for a, b in zip(cycles, cycles[1:])))
        self.assertGreaterEqual(minimum, required)
        return cycles

    def test_default_accepts_each_cycle(self):
        self.assertEqual(self.simulate(), list(range(12)))

    def test_requested_intervals(self):
        for interval in (1, 2, 3):
            with self.subTest(interval=interval):
                self.assertEqual(self.simulate(f"+AR_MIN_INTERVAL={interval}"),
                                 list(range(0, 12, interval)))

    def test_memory_backpressure_preserves_both_handshakes(self):
        self.assertEqual(self.simulate("+AR_MIN_INTERVAL=2", "+STALL_MEMORY"),
                         [0, 2, 5, 8, 11])

    def test_zero_interval_is_rejected(self):
        type(self).simulations += 1
        result = subprocess.run([str(self.binary), "+AR_MIN_INTERVAL=0"],
                                cwd=self.root, env=self.env, capture_output=True, text=True, timeout=15)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Read address interval must be positive", result.stdout + result.stderr)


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
    OperatorAddressIntervalTest.root = out
    OperatorAddressIntervalTest.env = tool_environment(out)
    OperatorAddressIntervalTest.verilator = str(Path(executable).resolve())
    OperatorAddressIntervalTest.simulations = 0
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(OperatorAddressIntervalTest)
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    passed = result.wasSuccessful() and result.testsRun == 4 and OperatorAddressIntervalTest.simulations == 6
    summary = {'passed': passed, 'tests_run': result.testsRun, 'expected_tests': 4,
               'simulations': OperatorAddressIntervalTest.simulations, 'expected_simulations': 6}
    (out / 'summary.json').write_text(json.dumps(summary, indent=2) + '\n')
    print(json.dumps(summary), flush=True)
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
