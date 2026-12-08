#!/usr/bin/env python3
"""Test the streaming Vivado report summary parsers with compact report excerpts."""
import importlib.util
from pathlib import Path
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[3]
MODULE = ROOT / 'scripts/fpga/summarize_vivado_reports.py'
spec = importlib.util.spec_from_file_location('summarize_vivado_reports', MODULE)
summary = importlib.util.module_from_spec(spec)
spec.loader.exec_module(summary)


class SummaryTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='vivado_report_summary_')
        self.addCleanup(self.temporary.cleanup)
        self.work = Path(self.temporary.name)

    def report(self, name, text):
        path = self.work / name
        path.write_text(text, encoding='utf-8')
        return path

    def test_utilization(self):
        path = self.report('utilization.rpt', '''
| Site Type | Used | Fixed | Available | Util% |
| Slice LUTs* | 1,234 | 0 | 10000 | 12.34 |
| Slice Registers | 567 | 0 | 20000 | 2.84 |
| Block RAM Tile | 12.5 | 0 | 100 | 12.50 |
| RAMB36/FIFO | 10 | 0 | 100 | 10.00 |
| RAMB18 | 5 | 0 | 200 | 2.50 |
| DSPs | 8 | 0 | 50 | 16.00 |
''')
        self.assertEqual(summary.parse_utilization(path), {
            'slice_luts': 1234, 'slice_registers': 567, 'dsps': 8,
            'bram_tiles': 12.5, 'ramb36': 10, 'ramb18': 5,
        })

    def test_routed_timing_summary(self):
        path = self.report('routed.rpt', '''
| Design Timing Summary
    WNS(ns)      TNS(ns)  TNS Failing Endpoints  TNS Total Endpoints      WHS(ns)      THS(ns)  THS Failing Endpoints  THS Total Endpoints     WPWS(ns)     TPWS(ns)  TPWS Failing Endpoints  TPWS Total Endpoints
    -------      -------  ---------------------  -------------------      -------      -------  ---------------------  -------------------     --------     --------  ----------------------  --------------------
     -2.413   -29960.523                  41666               170408        0.053        0.000                      0               170408        2.283        0.000                       0                 56067
''')
        value = summary.parse_timing_summary(path)
        self.assertEqual(value['scope'], 'design')
        self.assertEqual(value['max']['wns_ns'], -2.413)
        self.assertEqual(value['max']['failing_endpoints'], 41666)
        self.assertEqual(value['min']['wns_ns'], 0.053)
        self.assertEqual(value['pulse']['wns_ns'], 2.283)

    def test_out_of_context_timing_summary(self):
        path = self.report('ooc.rpt', '''
| Intra Clock Table
Clock             WNS(ns)      TNS(ns)  TNS Failing Endpoints  TNS Total Endpoints     WPWS(ns)     TPWS(ns)  TPWS Failing Endpoints  TPWS Total Endpoints
-----             -------      -------  ---------------------  -------------------     --------     --------  ----------------------  --------------------
clk                 0.866        0.000                      0                 1272        2.563        0.000                       0                   525
| Inter Clock Table
''')
        value = summary.parse_timing_summary(path)
        self.assertEqual(value['scope'], 'intra_clock')
        self.assertEqual(value['max']['wns_ns'], 0.866)
        self.assertEqual(value['max']['endpoints'], 1272)
        self.assertEqual(value['pulse']['wns_ns'], 2.563)
        self.assertIsNone(value['min'])

    def test_worst_path_and_unconstrained_counts(self):
        path = self.report('paths.rpt', '''
Timing Report
Slack (VIOLATED) :        -2.413ns  (required time - arrival time)
  Source:                 frame_init_q_reg/C
  Destination:            wide_error_q_reg[0]/D
  Path Type:               Setup (Max at Slow Process Corner)
  Requirement:             6.667ns
  Data Path Delay:        8.720ns  (logic 5.1ns route 3.6ns)
  Logic Levels:           19  (LUT6=10 CARRY4=4)
''')
        value = summary.parse_timing_path(path)
        self.assertEqual(value['slack_ns'], -2.413)
        self.assertEqual(value['startpoint'], 'frame_init_q_reg/C')
        self.assertEqual(value['endpoint'], 'wide_error_q_reg[0]/D')
        self.assertEqual(value['logic_levels'], 19)
        self.assertEqual(value['requirement_ns'], 6.667)
        checks = self.report('checks.rpt', '''
There are 1 input port with no input delay specified.
There is 1 input port with no input delay but user has a false path constraint.
There are 5 ports with no output delay specified.
There are 0 pins that are not constrained for maximum delay.
''')
        self.assertEqual(summary.parse_unconstrained(checks), {
            'inputs_without_delay': 1,
            'inputs_without_delay_false_path': 1,
            'outputs_without_delay': 5,
            'internal_endpoints_without_delay': 0,
        })

    def test_drc_summary_counts_checks_without_counting_details(self):
        path = self.report('drc.rpt', '''
Checks found: 12
| Rule | Severity | Description | Checks |
| R1 | Warning | Input pipelining | 8 |
| R2 | Critical Warning | Placement | 3 |
| R3 | Error | Routing | 1 |
2. REPORT DETAILS
R1#1 Warning
WARNING: text from a detail must not be counted twice
''')
        self.assertEqual(summary.parse_drc(path), {
            'fatal_errors': 0, 'errors': 1, 'critical_warnings': 3, 'warnings': 8})
        self.assertIsNone(summary.parse_drc(self.report('unknown.rpt', 'unrecognized report\n')))
        self.assertEqual(summary.parse_drc(self.report('empty.rpt', 'Checks found: 0\n')),
                         {'fatal_errors': 0, 'errors': 0, 'critical_warnings': 0, 'warnings': 0})

    def test_directory_summary_combines_reports(self):
        self.report('utilization.rpt', '''
| Slice LUTs* | 833 | 0 | 134600 | 0.62 |
| Slice Registers | 425 | 0 | 269200 | 0.16 |
| Block RAM Tile | 0 | 0 | 365 | 0.00 |
| RAMB36/FIFO | 0 | 0 | 365 | 0.00 |
| RAMB18 | 0 | 0 | 730 | 0.00 |
| DSPs | 5 | 0 | 740 | 0.68 |
''')
        self.report('timing_summary.rpt', '''
| Intra Clock Table
clk 0.866 0.000 0 1272 2.563 0.000 0 525
''')
        self.report('timing_paths.rpt', '''
Slack (MET) : 0.866ns
Source: i_factor_multiplier[7]
Destination: u_product/partial_high_low_reg/B[15]
Requirement: 6.667ns
Data Path Delay: 3.826ns
Logic Levels: 7
''')
        self.report('wide_error_paths.rpt', '''
Slack (MET) : 3.100ns
Source: minimum_q_reg[0][0]/Q
Destination: wide_error_q_reg[1]/D
Data Path Delay: 2.900ns
Logic Levels: 6
''')
        self.report('soc_top_core_clock.tsv',
                    'clock\tperiod_ns\tclock_kind\tdefinition_frequency_mhz\tdefinition_period_ns\n'
                    'clk\t6.6666667\tprimary\t150.0\t6.6666667\n')
        value = summary.summarize_directory(self.work)
        self.assertEqual(value['resources']['slice_luts'], 833)
        self.assertEqual(value['timing']['max']['wns_ns'], 0.866)
        self.assertEqual(value['worst_path']['logic_levels'], 7)
        self.assertEqual(value['targeted_path']['endpoint'], 'wide_error_q_reg[1]/D')
        self.assertEqual(value['clock']['definition_frequency_mhz'], 150.0)
        self.assertTrue(summary.render_text([value]).startswith(str(self.work.resolve()) + ' |'))


if __name__ == '__main__':
    unittest.main()
