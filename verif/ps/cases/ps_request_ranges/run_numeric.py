#!/usr/bin/env python3
"""使用独立存储模型检查指定源码目录的 INT32 帧数据。"""
from pathlib import Path
import runpy
import sys

ROOT = Path(__file__).resolve().parents[2]
if not any(arg == '--source-root' or arg.startswith('--source-root=') for arg in sys.argv[1:]):
    raise SystemExit('--source-root is required')
runpy.run_path(str(ROOT/'verif/ps/raw_store/run.py'), run_name='__main__')
