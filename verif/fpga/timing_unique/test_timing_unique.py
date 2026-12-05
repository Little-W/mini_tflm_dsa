import csv
import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('timing_unique', ROOT / 'scripts/fpga/timing_unique.py')
timing = importlib.util.module_from_spec(spec)
spec.loader.exec_module(timing)


class TimingTests(unittest.TestCase):
    def setUp(self):
        (ROOT / 'build').mkdir(exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(dir=ROOT / 'build')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def inputs(self, paths):
        table, report = self.root / 'input.tsv', self.root / 'input.rpt'
        with table.open('w', newline='') as stream:
            writer = csv.writer(stream, delimiter='\t', lineterminator='\n')
            writer.writerow(timing.FIELDS)
            for source, end, slack in paths:
                writer.writerow(['max', 'clk', '6.667', source, end, slack, '5'])
        with report.open('w') as stream:
            for i, (_, end, _) in enumerate(paths, 1):
                stream.write(f'===== Endpoint {i}: {end} =====\n')
            for source, end, slack in paths:
                stream.write(f'Slack (VIOLATED) : {slack}ns\n  Source: {source}\n  Destination: {end}\n')
        return table, report, self.root / 'out'

    def test_deduplication_and_numeric_sort(self):
        paths = [('src/A', 'dst/A', '-2'), ('src/B', 'dst/B', '-10'), ('src/C', 'dst/A', '-3')]
        table, report, out = self.inputs(paths)
        self.assertEqual(timing.process(table, report, out, 2), (3, 2, 2))
        with (out / 'selected.tsv').open() as stream:
            rows = list(csv.DictReader(stream, delimiter='\t'))
        self.assertEqual([r['slack_ns'] for r in rows], ['-10', '-3'])
        self.assertEqual([r['report_index'] for r in rows], ['2', '3'])

    def test_insufficient_and_invalid(self):
        table, report, out = self.inputs([('src/A', 'dst/A', '-1')])
        with self.assertRaisesRegex(ValueError, 'insufficient unique endpoints'):
            timing.process(table, report, out, 2)
        self.assertFalse(out.exists())
        table, report, out = self.inputs([('src/A', 'dst/A', 'NaN')])
        with self.assertRaisesRegex(ValueError, 'invalid'):
            timing.process(table, report, out, 1)

    def test_conflicting_duplicate(self):
        table, report, out = self.inputs([('src/A', 'dst/A', '-1'), ('src/B', 'dst/A', '-1')])
        with self.assertRaisesRegex(ValueError, 'conflicting'):
            timing.process(table, report, out, 1)

    def test_identical_duplicates(self):
        table, report, out = self.inputs([('src/A', 'dst/A', '-1'), ('src/A', 'dst/A', '-1')])
        self.assertEqual(timing.process(table, report, out, 1), (2, 1, 1))

    def test_report_mismatch(self):
        table, report, out = self.inputs([('src/A', 'dst/A', '-1')])
        report.write_text(report.read_text().replace('Destination: dst/A', 'Destination: dst/B'))
        with self.assertRaisesRegex(ValueError, 'does not match'):
            timing.process(table, report, out, 1)

    def test_invocation_from_another_directory(self):
        table, report, out = self.inputs([('src/A', 'dst/A', '-1')])
        result = subprocess.run(
            [sys.executable, str(ROOT / 'scripts/fpga/timing_unique.py'), '--table', str(table),
             '--report', str(report), '--output', str(out), '--count', '1'],
            cwd=self.root, capture_output=True, text=True, check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((out / 'selected.tsv').is_file())

    @unittest.skipUnless(shutil.which('tclsh'), 'tclsh unavailable')
    def test_vivado_export_rejects_insufficient_unique_endpoints(self):
        script = r'''
source [lindex $argv 0]
proc get_timing_paths {args} {
    if {$args ne "-delay_type max -nworst 1 -max_paths 2000 -no_report_unconstrained"} {
        error "unexpected query: $args"
    }
    set paths {}
    for {set i 0} {$i < 501} {incr i} { lappend paths $i }
    return $paths
}
proc get_property {key object} {
    switch -- $key {
        SLACK { return [expr {-$object / 1000.0}] }
        ENDPOINT_PIN { return [expr {$object % 499}] }
        NAME { return "endpoint_$object" }
        default { error "unexpected property $key" }
    }
}
set output [lindex $argv 1]
if {![catch {soc_reports::write_setup_endpoints $output soc_top 500 2000} message]} {
    error "expected insufficient-endpoint error"
}
if {![string match "Expected 500 distinct timing endpoints, found 499 in 501 paths*" $message]} {
    error "unexpected error: $message"
}
if {[llength [glob -nocomplain -directory $output *]] != 0} {
    error "incomplete export created files"
}
'''
        result = subprocess.run(
            ['tclsh', '/dev/stdin', str(ROOT / 'scripts/fpga/vivado_soc_reports.tcl'), str(self.root)],
            input=script, capture_output=True, text=True, check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == '__main__':
    unittest.main()
