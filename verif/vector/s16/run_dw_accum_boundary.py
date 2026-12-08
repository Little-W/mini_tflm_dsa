#!/usr/bin/env python3
"""验证 INT16 深度卷积累加器的算术边界。"""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'verif/support'))
from directed_verilator import run

if __name__ == '__main__':
    raise SystemExit(run('verif/vector/s16/s16_dw_accum_boundary_tb.sv',
                         'rtl/npu/conv/vector/s16_dw_vector_accum_grouped.sv',
                         'accum_tb', 'DW_ACCUM_BOUNDARY_PASS', __file__))
