"""检查逐周期比较使用的输入连接与完整端口解析。"""
from pathlib import Path
import tempfile
import unittest

from compare_reference import prepare_reference

ROOT = Path(__file__).resolve().parents[3]


class ReferenceConnectionsTest(unittest.TestCase):
    def temporary_directory(self):
        parent = ROOT / "build/verification/vector/reference_unit"
        parent.mkdir(parents=True, exist_ok=True)
        temporary = tempfile.TemporaryDirectory(dir=parent)
        self.addCleanup(temporary.cleanup)
        return Path(temporary.name)

    def prepare(self, declaration, phase="negedge"):
        folder = self.temporary_directory()
        source = folder / "engine.sv"
        source.write_text(declaration)
        files, report = prepare_reference(source, source, folder, phase=phase)
        return files[1].read_text(), report

    def test_wire_inputs_and_outputs(self):
        observer, report = self.prepare("""
module vector_engine #(
  parameter int TILE = 16
) (
  input wire logic clk, rst_n,
  input wire vector_engine_pkg::vector_engine_cfg_t cfg,
  input logic signed [7:0] values[TILE] = '{default:8'sd0},
  output logic ready,
  output logic [31:0] result[TILE]
);
endmodule
""")
        for name in ("clk", "rst_n", "cfg", "values"):
            self.assertIn(f".{name}(vector_engine.{name})", observer)
        for name in ("ready", "result"):
            self.assertIn(f".{name}(reference_{name})", observer)
        self.assertEqual(report["public_ports"], 6)
        self.assertEqual(report["compared_output_ports"], 2)
        self.assertEqual(report["comparison_phase"], "negedge")
        self.assertIn("@(negedge vector_engine.clk)", observer)

    def test_posedge_and_reset_are_explicit(self):
        observer, report = self.prepare("""
module vector_engine #(parameter int TILE = 16) (
  input logic clk,
  input logic rst_n,
  output logic ready
);
endmodule
""", phase="posedge")
        self.assertIn("@(posedge vector_engine.clk) if (vector_engine.rst_n)", observer)
        self.assertEqual(report["comparison_phase"], "posedge")
        self.assertEqual(report["reset_condition"], "rst_n")
        self.assertEqual(report["forwarded_parameters"], ["TILE"])
        self.assertEqual(report["compared_outputs"], ["ready"])

    def test_incompatible_parameters_are_rejected(self):
        folder = self.temporary_directory()
        declaration = """
module vector_engine #(parameter int TILE = 16) (
  input logic clk,
  output logic ready
);
endmodule
"""
        current, reference = folder / "current.sv", folder / "reference.sv"
        current.write_text(declaration)
        for incompatible in (declaration.replace("int TILE", "bit TILE"),
                             declaration.replace("TILE", "OTHER")):
            with self.subTest(reference=incompatible):
                reference.write_text(incompatible)
                with self.assertRaises(ValueError):
                    prepare_reference(reference, current, folder, phase="posedge")

    def test_unparsed_type_is_rejected(self):
        with self.assertRaises(ValueError):
            self.prepare("""
module vector_engine #(
  parameter int TILE = 16
) (
  input bit clk,
  output logic ready
);
endmodule
""")


if __name__ == "__main__":
    unittest.main()
