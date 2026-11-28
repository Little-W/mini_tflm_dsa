#!/usr/bin/env python3
"""构建实际 NPU 并检查输出格式、帧执行、写回与错误恢复。"""
from __future__ import annotations

import argparse
import importlib.util
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--source-root', type=Path, default=ROOT)
    parser.add_argument('--verilator', default='verilator')
    parser.add_argument('--jobs', type=int, default=2)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    spec = importlib.util.spec_from_file_location('capacity_npu', ROOT/'test/conv_npu/run.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    module.build(out/'sim', 16, args.verilator, args.jobs, cache_sets=256,
                 cache_policy=3, ps_compress=True, pool_bytes=49152, force_raw=True,
                 bus_width=64, shared_bank_bytes=8192, shared_bank_count=7,
                 source_root=args.source_root.resolve(), cache_line_bytes=128,
                 vector_pe_count=8, oa_s16_fifo_banks_max=4)
    subprocess.run([sys.executable, ROOT/'test/writeback_cyclic/run_npu.py',
                    '--out', out/'execution', '--sim', out/'sim'], check=True, cwd=ROOT)


if __name__ == '__main__':
    main()
