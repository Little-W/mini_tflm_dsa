"""检查共享存储用例的尺寸、配置与元数据。"""
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT))
from verif.ps.shared_npu import run


class GenerationTest(unittest.TestCase):
    def setUp(self):
        parent = ROOT/'build/verification/ps/shared_npu_unit'
        parent.mkdir(parents=True, exist_ok=True)
        self.directory = tempfile.TemporaryDirectory(dir=parent)
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)

    def make_case(self, out, name, rows, columns, reduction, dataflow, expected_error=0):
        directory = out/name
        directory.mkdir(parents=True)
        words = [0]*64
        words[3], words[4], words[5], words[8], words[52] = rows, reduction, columns, dataflow, expected_error
        (directory/'config.mem').write_text(''.join(f'{word:08x}\n' for word in words))
        (directory/'case.json').write_text(json.dumps({'expected_error': expected_error}))
        return directory

    def test_configure_records_actual_grouping(self):
        for mode in (0, 1):
            directory = self.make_case(self.root, f'case{mode}', 69, 35, 35, mode)
            run.configure(directory, banks=2, r=4, w=2, control=1, sync_tiling=True)
            words = [int(value, 16) for value in (directory/'config.mem').read_text().split()]
            metadata = json.loads((directory/'case.json').read_text())
            stream_rows, stream_columns = (35, 69) if mode else (69, 35)
            rows, columns = (stream_rows+15)//16, (stream_columns+15)//16
            self.assertEqual((words[6], words[7], words[61], words[62]), (4, 2, 1, 2))
            self.assertEqual(metadata['tiling'], {
                'ia_reuse': 4, 'w_reuse': 2, 'row_groups': (rows+3)//4,
                'col_groups': (columns+1)//2, 'row_tail_tiles': (rows-1)%4+1,
                'col_tail_tiles': (columns-1)%2+1})
            self.assertEqual(words[30], metadata['tiling']['row_groups'] | (metadata['tiling']['col_groups']<<16))
            self.assertEqual(words[31], metadata['tiling']['row_tail_tiles'] | (metadata['tiling']['col_tail_tiles']<<16))
            self.assertEqual((metadata['requested_r'], metadata['requested_w']), (4, 2))

    def test_all_cases_keep_dimensions_and_invalid_checks(self):
        def precision(out, size, *, name, rows, columns, reduction, dataflow, expected_error=0, **kwargs):
            self.assertEqual(size, 16)
            return self.make_case(out, name, rows, columns, reduction, dataflow, expected_error)

        def conv(out, size, reference, *, name, dataflow, **kwargs):
            return self.make_case(out, name, 361, 67, 27, dataflow)

        with patch.object(run.npu, 'precision_task', side_effect=precision), \
             patch.object(run.npu, 'task', side_effect=conv), \
             patch.object(run.npu, 'make_reference', return_value=None), \
             patch.object(run, 'zero_operands'):
            cases = run.generate(self.root/'cases')
        self.assertEqual(len(cases), 48)
        self.assertEqual(len({case.name for case in cases}), 48)
        for directory in cases:
            words = [int(value, 16) for value in (directory/'config.mem').read_text().split()]
            if not directory.name.startswith('invalid_') or directory.name.endswith('_recovery'):
                self.assertEqual(words[62], 2, directory.name)
                self.assertLessEqual(words[6], 4, directory.name)
                self.assertEqual(words[52], 0, directory.name)
        first = [int(value, 16) for value in (cases[0]/'config.mem').read_text().split()]
        self.assertEqual((first[3], first[4], first[5]), (69, 35, 35))
        for flow in ('ws', 'is'):
            pressure = self.root/'cases'/f'directory_pressure_{flow}'
            words = [int(value, 16) for value in (pressure/'config.mem').read_text().split()]
            self.assertEqual((words[6], words[7], words[61], words[62]), (4, 16, 14, 2))
        for name, banks, control in (('invalid_ia_count', 3, 0), ('invalid_wide_ia_bandwidth', 1, 1),
                                      ('invalid_ps_bank_allocation', 4, 1), ('invalid_reserved_control', 2, 64)):
            words = [int(value, 16) for value in (self.root/'cases'/name/'config.mem').read_text().split()]
            self.assertEqual((words[6], words[7], words[52], words[61], words[62]), (2, 2, 1, control, banks))


if __name__ == '__main__':
    unittest.main()
