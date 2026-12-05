#!/usr/bin/env python3
"""汇总连续读取格式、发出资格及完整请求流水级的检查结果。"""
import argparse
import hashlib
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reports', type=Path, required=True)
    parser.add_argument('--reference-log', type=Path, required=True)
    args = parser.parse_args()
    reports = args.reports.resolve()
    paths = dict(format=reports / 'format/summary.json', issue=reports / 'issue/summary.json',
                 pipeline=reports / 'equivalence/summary.json', mapping=reports / 'mapping/summary.json',
                 numeric8=reports / 'numeric8/rtl_status.json')
    results = {name: json.loads(path.read_text()) for name, path in paths.items()}
    for name in ('format', 'issue', 'pipeline'):
        assert results[name]['passed']
    assert results['numeric8']['status'] == 'PASS'
    assert results['mapping']['current']['graph_complete']
    assert results['mapping']['current']['all_inputs_and_state_to_register_depth'] <= 10
    for name in ('format', 'issue', 'pipeline', 'numeric8'):
        for filename, expected in results[name]['source_sha256'].items():
            assert digest(filename) == expected, (name, filename)
    current_log = Path(results['numeric8']['log'])
    prefixes = ('FRONTEND_CONFIG_PROFILE', 'FRONTEND_QUEUE_PROFILE', 'FRONTEND_FAST_PROFILE',
                'RTL_FRONTEND_JOB_PASS', 'RTL_FRONTEND_PASS', 'CONV_DESCRIPTOR_REQUEST_PROFILE')
    def selected(path):
        return [line for line in path.read_text().splitlines() if line.startswith(prefixes)]
    current, reference = selected(current_log), selected(args.reference_log)
    assert current == reference and len(current) >= 129
    cycles = int(re.search(r'RTL_FRONTEND_PASS jobs=42 cycles=(\d+)', current_log.read_text())[1])
    destination = HERE / 'results'
    destination.mkdir(exist_ok=True)
    for name, result in results.items():
        (destination / (name + '.json')).write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
    numeric = dict(passed=True, jobs=42, configurations=1024, cycles=cycles,
                   identical_statistic_lines=len(current), reference_log_sha256=digest(args.reference_log),
                   current_log_sha256=digest(current_log))
    (destination / 'numeric_comparison.json').write_text(json.dumps(numeric, indent=2) + '\n')
    summary = dict(passed=True, architecture='固定格式并行比较，首项和后续项资格在六输入条件中选择',
        input_constraints=[], clocked_state_changed=False,
        formal_cases=len(results['pipeline']['formal']) + len(results['format']['profiles']) + len(results['issue']['modes']),
        complete_pipeline_equivalent_bits=sum(item['compared_bits'] for item in results['pipeline']['formal']),
        complete_pipeline_four_state_checks=sum(item['checks'] for item in results['pipeline']['four_state']),
        format_four_state_checks=sum(item['checks'] for case in results['format']['profiles'] for item in case['four_state']),
        issue_exhaustive_four_state_patterns=sum(item['four_state_patterns'] for item in results['issue']['modes']),
        numeric8=numeric, mapping=results['mapping'],
        report_sha256={name: digest(path) for name, path in paths.items()},
        source_sha256={str(path.relative_to(ROOT)): digest(path) for path in [
            ROOT / 'rtl/npu/conv/conv_im2col_row_lookahead.sv',
            ROOT / 'rtl/npu/conv/conv_im2col_format_match.sv',
            ROOT / 'rtl/npu/conv/conv_im2col_lookahead_issue.sv']})
    (HERE / 'validation.json').write_text(json.dumps(summary, ensure_ascii=False, indent=2) + '\n')
    print(json.dumps({key: summary[key] for key in ('passed', 'formal_cases', 'complete_pipeline_equivalent_bits',
        'complete_pipeline_four_state_checks', 'format_four_state_checks', 'issue_exhaustive_four_state_patterns')}, ensure_ascii=False))


if __name__ == '__main__':
    main()
