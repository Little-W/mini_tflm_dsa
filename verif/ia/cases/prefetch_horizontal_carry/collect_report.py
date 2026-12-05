#!/usr/bin/env python3
"""汇总横向进位优化的完整状态、四态、协议及实际映射结果。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--validation', type=Path, required=True)
    parser.add_argument('--mapping', type=Path, required=True)
    parser.add_argument('--public-critical', type=Path, required=True)
    parser.add_argument('--out', type=Path, default=Path(__file__).resolve().parent)
    args = parser.parse_args()
    validation = json.loads((args.validation/'summary.json').read_text())
    mapping = json.loads((args.mapping/'horizontal_measurement.json').read_text())
    public = json.loads((args.public_critical/'summary.json').read_text())
    if not validation['passed'] or not validation['sources_unchanged'] or not public['passed']:
        raise ValueError('完整预取及公开算术检查没有完成')
    for hashes in (validation['source_sha256']['current'], mapping['source_sha256']['current'],
                   public['source_sha256']):
        for name, expected in hashes.items():
            if digest(ROOT/name) != expected:
                raise ValueError('正式检查后的源码发生变化：'+name)
    result = dict(passed=True, reference_commit=validation['reference_commit'],
        source_sha256=validation['source_sha256'], external_input_assumptions=[],
        complete_prefetch_formal=[item for item in validation['formal'] if item['kind']=='complete_prefetch'],
        arithmetic_formal=[item for item in validation['formal'] if item['kind']=='complete_arithmetic'],
        prefetch_four_state=validation['prefetch_four_state'],
        prefetch_protocol=validation['prefetch_protocol'],
        arithmetic_four_state=validation['arithmetic_four_state'],
        public_critical=public,
        report_sha256={str(path): digest(path) for path in
            (args.validation/'summary.json', args.mapping/'horizontal_measurement.json',
             args.public_critical/'summary.json')})
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    (out/'validation.json').write_text(json.dumps(result, ensure_ascii=False, indent=2)+'\n')
    (out/'measurement.json').write_text(json.dumps(mapping, ensure_ascii=False, indent=2)+'\n')
    print('PREFETCH_HORIZONTAL_VALIDATION_PASS',
          'formal='+str(len(result['complete_prefetch_formal'])),
          'cycles='+str(sum(item['cycles'] for item in result['prefetch_four_state'])),
          'comparisons='+str(sum(item['output_comparisons'] for item in result['prefetch_four_state'])))


if __name__ == '__main__':
    main()
