#!/usr/bin/env python3
"""比较原生 C 规划结果和 Python 接口的逐字段输出。"""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--rv32-report', type=Path, required=True)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    report_path = args.rv32_report.resolve(strict=True)
    if not report_path.is_file():
        parser.error('参考报告必须是文件')
    out = resolve_build_directory(args.out)
    if (out == (ROOT / 'build').resolve() or report_path.is_relative_to(out) or
            (out.exists() and (not out.is_dir() or any(out.iterdir())))):
        parser.error('输出目录必须为空，且不能包含参考报告')
    out.mkdir(parents=True, exist_ok=True)
    os.environ.update(tool_environment(out))
    source = ROOT / 'scripts/capacity/device_planner.py'
    inputs = [source, source.with_name('planner_bridge.c'), ROOT / 'drivers/gempact_tiling.h',
              report_path, Path(__file__).resolve(), ROOT / 'veri/sim/build_paths.py']
    before = {str(path): digest(path) for path in inputs}
    spec = importlib.util.spec_from_file_location('capacity_device_planner', source)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    module.ROOT = out
    records = json.loads(report_path.read_text())['reports']['current']['rows']
    if not isinstance(records, list) or not records:
        raise ValueError('参考报告没有规划结果')
    checks = 0
    for row in records:
        if (len(row['request']) != len(module.REQUEST_FIELDS) or
                len(row['shared_memory']) != len(module.SHARED_FIELDS) or
                len(row['geometry']) != len(module.GEOMETRY_FIELDS) or not row['plan']):
            raise ValueError('参考报告的字段数量无效')
        request = dict(zip(module.REQUEST_FIELDS, row['request']))
        memory = dict(zip(module.SHARED_FIELDS, row['shared_memory']))
        geometry = dict(zip(module.GEOMETRY_FIELDS, row['geometry']))
        actual = module.plan(request, memory if memory['total_bytes'] else None,
                             geometry if geometry['source_bytes'] else None)
        for field, expected in row['plan'].items():
            if field == 'candidates_evaluated':
                continue
            parts = field.split('.')
            value = actual[parts[0]][parts[1]] if len(parts) == 2 else actual[field]
            if value != expected:
                raise ValueError(f'规划结果不匹配: {row["model"]} {row["operator"]} {field}')
            checks += 1
    if not checks or any(digest(path) != before[str(path)] for path in inputs):
        raise ValueError('没有有效比较，或者测试输入发生变化')
    result = {'passed': True, 'requests': len(records), 'compared_fields': checks, 'input_sha256': before}
    (out / 'summary.json').write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps({'passed': True, 'requests': len(records), 'compared_fields': checks}))


if __name__ == '__main__':
    main()
