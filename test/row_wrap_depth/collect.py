#!/usr/bin/env python3
"""核对最终源码并收集回绕函数检查和实际寄存器路径结果。"""
import argparse
import json
from pathlib import Path

from models import HERE, ROOT, GEOMETRY, FRONTEND, digest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', type=Path, required=True)
    parser.add_argument('--mapping', type=Path, required=True)
    parser.add_argument('--positions', type=Path, required=True)
    parser.add_argument('--out', type=Path, default=HERE/'results')
    args = parser.parse_args()
    check_path, map_path, position_path = [path.resolve()/'summary.json' for path in
                                          (args.check, args.mapping, args.positions)]
    check, mapping, positions = [json.loads(path.read_text()) for path in
                                 (check_path, map_path, position_path)]
    if not all(report['passed'] for report in (check, mapping, positions)):
        raise RuntimeError('回绕检查或映射尚未结束')
    sources = (GEOMETRY, FRONTEND, ROOT/'rtl/npu/conv/im2col/geometry/conv_output_width_nonzero.sv',
               ROOT/'rtl/common/logic/zero_reduce.sv', ROOT/'rtl/npu/conv/im2col/geometry/conv_im2col_wrap_state.sv')
    hashes = {}
    for path in sources:
        value = digest(path)
        if check['source_sha256'].get(str(path)) != value or mapping['source_sha256'].get(str(path)) != value:
            raise RuntimeError('生产源码与已完成记录不同：'+str(path))
        hashes[str(path.relative_to(ROOT))] = value
    if positions['source_sha256'].get(str(GEOMETRY)) != hashes[str(GEOMETRY.relative_to(ROOT))]:
        raise RuntimeError('位置函数检查使用了不同源码')
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    validation = dict(passed=True, source_sha256=hashes, unchanged_scope=check['unchanged_scope'],
        formal_properties=check['formal_properties'], four_state_comparisons=check['four_state_comparisons'],
        group_exhaustive_comparisons_per_mode=check['group_exhaustive_comparisons_per_mode'],
        input_assumptions=[], state_assumptions=[], excluded_outputs=[], cases=check['cases'],
        geometry_position=dict(formal=positions['formal'], four_state=positions['four_state']),
        report_sha256=dict(check=digest(check_path), positions=digest(position_path)))
    (out/'validation.json').write_text(json.dumps(validation, ensure_ascii=False, indent=2)+'\n')
    result = dict(passed=True, source_sha256=hashes, cases=mapping['cases'],
                  report_sha256=digest(map_path), complete_frontend_mapping=False)
    if result['cases']['width_current']['longest_register_path_cells'] > 2:
        raise RuntimeError('完整宽度归并超过两级')
    for name in ('width', 'connected'):
        if result['cases'][name+'_current']['resources']['flip_flops'] != \
                result['cases'][name+'_reference']['resources']['flip_flops']:
            raise RuntimeError('寄存器数量发生变化')
    if max(result['cases']['connected_current']['width_to_wrap_depth'].values()) > 10:
        raise RuntimeError('宽度到实际回绕寄存器的路径超过十级')
    (out/'mapping.json').write_text(json.dumps(result, ensure_ascii=False, indent=2)+'\n')
    print('ROW_WRAP_COLLECT_PASS', out)


if __name__ == '__main__':
    main()
