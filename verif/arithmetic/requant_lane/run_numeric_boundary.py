#!/usr/bin/env python3
"""验证共享重量化通道的数值极值与独立激活上下限。"""
import sys
from pathlib import Path

ROOT=Path(__file__).resolve().parents[3]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'verif/support'))
from directed_verilator import run

if __name__=='__main__':
    raise SystemExit(run('verif/arithmetic/requant_lane/tb_requant_numeric_boundary.sv',
                         'rtl/npu/writeback/requant/requant_compute_lane.sv',
                         'requant_numeric_boundary_tb','REQUANT_NUMERIC_BOUNDARY_PASS cases=4 lanes=4 checks=16',
                         __file__,synthesis=True))
