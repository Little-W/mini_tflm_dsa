#!/usr/bin/env python3
import importlib.util
from pathlib import Path
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[3] / 'scripts/fpga/summarize_vivado_warnings.py'
spec = importlib.util.spec_from_file_location('summarize_vivado_warnings', SCRIPT)
summary = importlib.util.module_from_spec(spec)
spec.loader.exec_module(summary)


class WarningSummaryTests(unittest.TestCase):
    def test_counts_samples_and_suppression(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / 'vivado.log'
            log.write_text("""WARNING: [Synth 8-7137] first register
WARNING: [Synth 8-7137] second register
CRITICAL WARNING: [Common 17-741] unavailable store
INFO: [Common 17-14] Message 'Synth 8-7137' appears 100 times and further instances of the messages will be disabled.
WARNING: [Synth 8-10507] duplicate attribute
""", encoding='utf-8')
            result = summary.summarize(log, 1)
        rows = result['messages']
        self.assertEqual(rows[0]['code'], 'Synth 8-7137')
        self.assertEqual(rows[0]['printed_count'], 2)
        self.assertTrue(rows[0]['further_messages_suppressed'])
        self.assertEqual(rows[0]['samples'], [{'line': 1, 'message': 'first register'}])
        self.assertEqual(len(rows), 3)

    def test_empty_and_zero_samples(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / 'vivado.log'
            log.write_text('WARNING: [Synth 1-1] message\n', encoding='utf-8')
            self.assertEqual(summary.summarize(log, 0)['messages'][0]['samples'], [])
            log.write_text('', encoding='utf-8')
            self.assertEqual(summary.summarize(log)['messages'], [])


if __name__ == '__main__':
    unittest.main()
