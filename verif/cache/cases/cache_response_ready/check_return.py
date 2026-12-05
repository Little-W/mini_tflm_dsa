#!/usr/bin/env python3
"""检查同步 RAM 返回、响应队列及完整四态数据选择。"""
from pathlib import Path
import runpy

if __name__ == '__main__':
    runpy.run_path(str(Path(__file__).resolve().parents[1]/'cache_read_result/check_return.py'),
                   run_name='__main__')
