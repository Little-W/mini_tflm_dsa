#!/usr/bin/env python3
"""Exercise conditional observation checks without running RTL tools."""
import unittest

from check_rtl import check_synthesis_defines, scan_guards

CPU = 'rtl/soc/cpu/picorv32_npu.v'
FRONT = 'rtl/soc/cpu/picorv32_frontend.sv'
NPU = 'rtl/npu/example.sv'
ASIC = 'asic/rtl/example.sv'


class ObservationChecks(unittest.TestCase):
    def test_cpu_formal_and_definition_branches(self):
        text = '''`ifdef FORMAL
`define assert(assert_expr) assert(assert_expr)
assert(ok);
`else
`define assert(assert_expr) empty_statement
`endif
'''
        self.assertEqual(scan_guards(text, CPU), [])
        self.assertTrue(scan_guards(text, NPU))

    def test_debug_definition_and_macro_call(self):
        text = '''`ifdef DEBUG
`define debug(debug_command) debug_command
`else
`define debug(debug_command)
`endif
`debug($display("hello");)
'''
        self.assertEqual(scan_guards(text, CPU), [])
        self.assertTrue(scan_guards(text, ASIC))
        self.assertTrue(scan_guards(text.replace('debug_command\n', '$fatal\n', 1), CPU))

    def test_cpu_debug_and_unprotected_calls(self):
        self.assertEqual(scan_guards('`ifdef DEBUGASM\n$display("x");\n`endif\n', FRONT), [])
        for text in ('$display("x");', '$fatal(1);', 'assert(ok);', '`ifdef DEBUG\n$fatal(1);\n`endif'):
            with self.subTest(text=text):
                self.assertTrue(scan_guards(text, FRONT))

    def test_npu_and_asic_guards_remain_required(self):
        for path in (NPU, ASIC):
            self.assertEqual(scan_guards('`ifdef NPU_SIM_ASSERT\nassert(ok);\n`endif\n', path), [])
            self.assertTrue(scan_guards('`ifdef FORMAL\nassert(ok);\n`endif\n', path))
            self.assertTrue(scan_guards('`ifdef DEBUG\n$display("x");\n`endif\n', path))

    def test_else_elsif_and_nested_contradiction(self):
        self.assertEqual(scan_guards('`ifndef NPU_SIM_ASSERT\n`else\nassert(ok);\n`endif\n', NPU), [])
        self.assertTrue(scan_guards('`ifdef NPU_SIM_ASSERT\n`else\nassert(ok);\n`endif\n', NPU))
        self.assertTrue(scan_guards('`ifdef OTHER\n`elsif NPU_SIM_ASSERT\n`else\nassert(ok);\n`endif\n', NPU))
        self.assertEqual(scan_guards('`ifdef NPU_SIM_ASSERT\n`ifndef NPU_SIM_ASSERT\n$fatal;\n`endif\n`endif\n', NPU), [])

    def test_comments_strings_and_malformed_conditions(self):
        self.assertEqual(scan_guards('// assert(x);\nstring s = "$display";\n', NPU), [])
        self.assertTrue(scan_guards('`else\n', NPU))
        self.assertTrue(scan_guards('`ifdef FORMAL\n', CPU))

    def test_synthesis_configuration_must_be_explicit_and_safe(self):
        self.assertTrue(check_synthesis_defines(None))
        self.assertTrue(check_synthesis_defines(['SYNTHESIS', 'FORMAL']))
        self.assertTrue(check_synthesis_defines(['DEBUGASM']))
        self.assertTrue(check_synthesis_defines(['DEBUG']))
        self.assertTrue(check_synthesis_defines(['SYNTHESIS', 'ASIC_SYNTHESIS']))


if __name__ == '__main__':
    unittest.main()
