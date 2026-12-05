#!/usr/bin/env python3
"""核对完整上下文、选择器四态比较和实际寄存器映射后生成验证摘要。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reports', type=Path, required=True)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    reports = args.reports.resolve()
    results = {name: json.loads((reports / name / 'summary.json').read_text())
               for name in ('helper', 'context', 'mapping')}
    for name, result in results.items():
        if not result['passed']:
            raise RuntimeError(name + ' 未通过')
        for source, expected in result['source_sha256'].items():
            if digest(ROOT / source) != expected:
                raise RuntimeError('源码与已验证记录不一致：' + source)
    helper, context, mapping = (results[name] for name in ('helper', 'context', 'mapping'))
    if not helper['all_input_bits_cover_01xz']:
        raise RuntimeError('选择器完整输入四态覆盖未完成')
    report = dict(passed=True,
        design='三个运行地址候选先归并，描述符和当前地址仅参与最终选择',
        reference_context_commit=context['reference_commit'],
        formal_count=len(helper['formal'])+len(context['formal']),
        helper_formal=helper['formal'], context_formal=context['formal'],
        scalar_exhaustive_four_state=helper['scalar_exhaustive_four_state'],
        wide_four_state_samples=helper['wide_four_state_samples'],
        wide_input_bits=helper['wide_input_bits'],
        context_four_state_samples=context['four_state_samples'],
        context_four_state_coverage=context['four_state_coverage'],
        total_four_state_samples=helper['scalar_exhaustive_four_state']+
            helper['wide_four_state_samples']+context['four_state_samples'],
        mapping=mapping['cases'], assumptions=[],
        source_sha256={key: value for item in results.values() for key, value in item['source_sha256'].items()},
        report_sha256={name: digest(reports / name / 'summary.json') for name in results})
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
    print('REQUEST_ADDRESS_VALIDATION_PASS', flush=True)


if __name__ == '__main__':
    main()
