#!/usr/bin/env python3
"""对参考提交检查关闭预读和单项队列的全部保存状态与公开输出。"""
from __future__ import annotations

import argparse
from pathlib import Path
import runpy
import sys

ROOT = Path(__file__).resolve().parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reference', required=True)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--single-only', action='store_true')
    args = parser.parse_args()
    runner = runpy.run_path(str(ROOT/'test/cache_queued_preview/check_parent.py'))
    run = runner['main']
    saved_arguments = sys.argv
    try:
        if not args.single_only:
            sys.argv = [str(ROOT/'test/cache_queued_preview/check_parent.py'),
                        '--reference', args.reference, '--preview', '0', '--jobs', '1',
                        '--out', str(args.out/'preview_off')]
            run()
        run.__globals__['PROFILES'] = (
            dict(SETS=2, WAYS=1, LINE_BYTES=8, BUS_WIDTH=32, READ_WIDTH=32, DEMAND_DEPTH=1),
            dict(SETS=4, WAYS=2, LINE_BYTES=32, BUS_WIDTH=64, READ_WIDTH=128, DEMAND_DEPTH=1),
        )
        sys.argv = [str(ROOT/'test/cache_queued_preview/check_parent.py'),
                    '--reference', args.reference, '--preview', '1', '--jobs', '1',
                    '--out', str(args.out/'single_request')]
        run()
    finally:
        sys.argv = saved_arguments


if __name__ == '__main__':
    main()
