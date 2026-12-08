#!/usr/bin/env python3
"""验证 INT16 窗口稀疏掩码的跨字拼接。"""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'verif/support'))
from directed_verilator import run

if __name__ == '__main__':
    raise SystemExit(run('verif/dma/window/tests/tb_s16_window_sparse.sv',
                         'rtl/npu/dma/window/s16_window_coalesce.sv',
                         'window_sparse_tb', 'WINDOW_SPARSE_PASS', __file__))
