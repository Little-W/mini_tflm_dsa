#!/usr/bin/env python3
"""核对生产源码摘要，并收集完整比较与实际连接映射结果。"""
import argparse
import hashlib
import json
from pathlib import Path

from cases import HERE, ROOT, INCREMENTS, LANES


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', type=Path, required=True)
    parser.add_argument('--mapping', type=Path, required=True)
    parser.add_argument('--out', type=Path, default=HERE/'results')
    args = parser.parse_args()
    check_path = args.check.resolve()/'summary.json'
    mapping_path = args.mapping.resolve()/'summary.json'
    check = json.loads(check_path.read_text())
    mapping = json.loads(mapping_path.read_text())
    if not check['passed'] or not mapping['passed']:
        raise RuntimeError('完整检查或映射尚未结束')
    files = ('rtl/common/conditional_increment.sv',
             'rtl/npu/conv/im2col/shared/conv_group_range_select.sv', 'rtl/npu/conv/im2col/geometry/conv_stream_epoch_sum.sv',
             'rtl/npu/conv/im2col/geometry/conv_im2col_geometry.sv', 'rtl/npu/conv/im2col/stream/conv_im2col_stream.sv')
    hashes = {}
    for name in files:
        path = ROOT/name
        hashes[name] = digest(path)
        for report in (check, mapping):
            if report['source_sha256'].get(str(path)) != hashes[name]:
                raise RuntimeError('生产源码与已完成的检查不一致：'+name)
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    validation = dict(passed=True, reference_revision=check['reference_revision'],
        source_sha256=hashes, report_sha256=digest(check_path),
        formal_properties=check['formal_properties'], four_state_comparisons=check['four_state_comparisons'],
        parameter_scope=dict(increment_width_group_pairs=INCREMENTS, increment_native_groups=[0, 1],
                             lanes=LANES, modes=['generic', 'fpga']),
        input_assumptions=[], selection_encoding_assumptions=[], excluded_outputs=[], excluded_state=[],
        cases=check['cases'])
    (out/'validation.json').write_text(json.dumps(validation, ensure_ascii=False, indent=2)+'\n')
    result = dict(passed=True, source_sha256=hashes, report_sha256=digest(mapping_path),
                  scope=mapping['scope'], cases=mapping['cases'], comparisons=mapping['comparisons'])
    for name, row in mapping['comparisons'].items():
        reference = mapping['cases'][name+'_reference']
        current = mapping['cases'][name+'_current']
        if current['resources']['flip_flops'] != reference['resources']['flip_flops']:
            raise RuntimeError('寄存器数量发生变化：'+name)
        if row['current_depth'] > row['reference_depth']:
            raise RuntimeError('完整组合路径增加：'+name)
    (out/'mapping.json').write_text(json.dumps(result, ensure_ascii=False, indent=2)+'\n')
    print('UNUSED_GROUPS_COLLECT_PASS', out)


if __name__ == '__main__':
    main()
