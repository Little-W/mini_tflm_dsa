#!/usr/bin/env python3
"""Inspect shared-requantization interfaces and fixed references without compiling."""
import json
from pathlib import Path
import sys
import tempfile
import unittest
sys.dont_write_bytecode=True
sys.path.insert(0,str(Path(__file__).resolve().parents[3]))
from verif.arithmetic.shared_requant import run_shared as api


class SharedRequantManagerTests(unittest.TestCase):
    def setUp(self):
        parent=api.ROOT/'build/verification/unit/shared_requant_manager';parent.mkdir(parents=True,exist_ok=True)
        temporary=tempfile.TemporaryDirectory(dir=parent);self.addCleanup(temporary.cleanup)
        self.directory=Path(temporary.name)

    def test_catalog_preserves_all_six_cases(self):
        before=api.digest(api.CATALOG_PATH)
        self.assertEqual(set(api.CASES),{'nmsis_1','nmsis_2','nmsis_3','nmsis_16','matrix_cycle_2','matrix_cycle_16'})
        self.assertEqual([case['samples'] for case in api.CATALOG['cases'] if case['kind']=='shared_dw'],[201784]*4)
        self.assertEqual(api.digest(api.CATALOG_PATH),before)

    def test_formal_matrix_interface_is_complete(self):
        files=api.select_rtl(api.ROOT,extended=False)
        self.assertIn(api.ROOT/'rtl/npu/writeback/requant/vec_requant.sv',files)
        self.assertIn(api.ROOT/'rtl/npu/writeback/requant/requant_shared_multiplier.sv',files)

    def test_extended_interface_cannot_be_supplied_by_comments(self):
        directory=self.directory/'rtl';directory.mkdir()
        formal=api.ROOT/'rtl/npu/writeback/requant'
        for name in ('vec_requant.sv','requant_compute_lane.sv','requant_group_buffer.sv'):
            text=(formal/name).read_text().replace('i_group_waiting','unavailable_group_waiting')
            (directory/name).write_text(text+'\n// i_group_waiting i_s16_req_valid o_s16_cancelled_mask o_dw_cancelled_mask\n')
        with self.assertRaises(RuntimeError):api.select_rtl(directory,extended=True)

    def test_fixed_references_have_complete_inputs(self):
        before=api.digest(api.GOLDEN)
        seed=json.loads(api.GOLDEN.read_text())['seed']
        for name in ('matrix_cycle_2','matrix_cycle_16'):
            path=api.fixed_reference(api.CASES[name],seed)
            self.assertTrue(path.is_file())
            with self.assertRaises(RuntimeError):api.fixed_reference(api.CASES[name],seed+1)
        self.assertEqual(api.digest(api.GOLDEN),before)

    def test_generated_cycle_sources_remain_in_build(self):
        tb,main=api.prepare_cycle_sources(self.directory,978451,parameter_output=False)
        self.assertTrue(tb.is_relative_to(api.ROOT/'build'))
        self.assertNotIn(',.p_parameter_output(p_parameter_output)',tb.read_text())
        self.assertIn('CYCLE_TRACE_FNV64=',main.read_text())
        self.assertIn('REQUANT_INPUT_TRACE',main.read_text())


if __name__=='__main__':unittest.main()
