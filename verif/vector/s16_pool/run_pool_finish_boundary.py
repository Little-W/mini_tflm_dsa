#!/usr/bin/env python3
"""验证 INT16 池化结果处理的边界。"""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'verif/support'))
from directed_verilator import run

if __name__ == '__main__':
    raise SystemExit(run('verif/vector/s16_pool/pool_finish_boundary_tb.sv',
                         'rtl/npu/conv/vector/s16_pool/s16_pool_shared_finish.sv',
                         'boundary_tb', 'POOL_FINISH_BOUNDARY_PASS cases=10', __file__))
