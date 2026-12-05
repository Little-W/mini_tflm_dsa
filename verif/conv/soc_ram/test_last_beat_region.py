"""检查末拍区域规范化的边界。"""
import unittest
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT/'verif/top/cases/soc_ram_next_addr'))
from common import LAST_BEAT


class LastBeatRegionTest(unittest.TestCase):
    def test_normalization_preserves_surrounding_logic(self):
        start = '    wire rd_issue_any = rd_can_issue || rd_pipe_cmd;\n'
        end = '    wire [1:0] rd_issue_resp =\n'
        older = start + '    wire rd_issue_last = rd_issue_beat == rd_issue_len;\n' + end
        newer = start + '    logic rd_issue_last;\n    assign rd_issue_last = comparison;\n' + end
        normalize = lambda value: LAST_BEAT.sub('<last_beat>\n', value)
        self.assertEqual(normalize(older), normalize(newer))
        self.assertNotEqual(normalize(older), normalize(newer.replace('rd_can_issue ||', 'other ||')))
        self.assertNotEqual(normalize(older), normalize(newer.replace('rd_issue_resp', 'other_resp')))
        self.assertEqual(len(LAST_BEAT.findall(older)), 1)
        self.assertEqual(len(LAST_BEAT.findall(newer)), 1)


if __name__ == '__main__':
    unittest.main()
