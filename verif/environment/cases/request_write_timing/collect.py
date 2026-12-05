#!/usr/bin/env python3
"""收集请求字段写入结构的形式、四态、映射和前端数值检查。"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reports', type=Path, required=True)
    args = parser.parse_args()
    reports = args.reports.resolve()
    destination = HERE / 'results'
    destination.mkdir(exist_ok=True)
    paths = dict(enable=reports / 'enable/summary.json',
                 equivalence=reports / 'equivalence/summary.json',
                 mapping=reports / 'mapping/summary.json',
                 numeric8=reports / 'numeric8/rtl_status.json')
    results = {name: json.loads(path.read_text()) for name, path in paths.items()}
    additional = reports / 'additional/summary.json'
    if additional.exists():
        extra = json.loads(additional.read_text())
        assert extra['passed'] and extra['source_sha256'] == results['equivalence']['source_sha256']
        existing = {tuple(case['parameters'].items()) for case in results['equivalence']['formal']}
        assert not any(tuple(case['parameters'].items()) in existing for case in extra['formal'])
        for field in ('formal', 'four_state'):
            results['equivalence'][field].extend(extra[field])
    assert results['enable']['passed'] and results['equivalence']['passed']
    assert results['numeric8']['status'] == 'PASS'
    assert results['mapping']['current']['graph_complete']
    assert results['mapping']['current']['longest_register_path_cells'] <= 10
    assert all(depth == 1 for name, depth in results['mapping']['current']['paths'].items()
               if name.startswith(('i_request_valid_', 'i_address_', 'i_seed_address_',
                                   'i_pixel_', 'i_seed_pixel_')))
    for name in ('enable', 'equivalence', 'numeric8'):
        for filename, expected in results[name]['source_sha256'].items():
            assert digest(filename) == expected, (name, filename)
    for name, path in paths.items():
        (destination / (name + '.json')).write_text(json.dumps(results[name], ensure_ascii=False, indent=2) + '\n')
    summary = dict(passed=True, architecture='并行形成地址和元数据的最终保存许可，保持全部输出周期',
        constraints=[], clocked_state_changed=False,
        formal_cases=len(results['equivalence']['formal']) + len(results['enable']['results']),
        equivalent_bits=sum(case['compared_bits'] for case in results['equivalence']['formal']),
        complete_state_four_state_checks=sum(case['checks'] for case in results['equivalence']['four_state']),
        exhaustive_enable_four_state_patterns=sum(case['four_state_patterns'] for case in results['enable']['results']),
        mapping=results['mapping'],
        report_sha256={name: digest(path) for name, path in paths.items()},
        results='test/request_write_timing/results',
        source_sha256={str(path.relative_to(ROOT)): digest(path) for path in [
            ROOT / 'rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_pipeline.sv',
            ROOT / 'rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_payload.sv',
            ROOT / 'rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_write_enable.sv',
            ROOT / 'rtl/npu/conv/im2col/request/row_lookahead/conv_im2col_row_lookahead.sv',
            ROOT / 'rtl/npu/conv/im2col/request/row_lookahead/conv_im2col_format_match.sv',
            ROOT / 'rtl/npu/conv/im2col/request/row_lookahead/conv_im2col_lookahead_issue.sv']})
    (HERE / 'validation.json').write_text(json.dumps(summary, ensure_ascii=False, indent=2) + '\n')
    print(json.dumps({key: summary[key] for key in ('passed', 'formal_cases', 'equivalent_bits',
        'complete_state_four_state_checks', 'exhaustive_enable_four_state_patterns')}, ensure_ascii=False))


if __name__ == '__main__':
    main()
