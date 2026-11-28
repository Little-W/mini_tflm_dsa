#!/usr/bin/env python3
"""汇总比较器属性选择、坐标检查和真实寄存边界的资源测量。"""
import argparse
import hashlib
import json
from pathlib import Path

ROOT=Path(__file__).resolve().parents[2]
HERE=Path(__file__).resolve().parent
BINDINGS=[
    'rtl/npu/conv/conv_coordinate_range.sv',
    'rtl/npu/conv/conv_coordinate_limit.sv',
    'rtl/npu/conv/conv_tile_remaining_range.sv',
    'rtl/npu/conv/conv_im2col_prefetch.sv',
    'rtl/npu/dma/cache/conv_windowed_cache.sv',
    'rtl/npu/conv/vector/vector_interval_bound.sv',
    'rtl/npu/loaders/ia/ia_loader_ctrl.sv',
]


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--checks',type=Path,nargs='+',required=True)
    parser.add_argument('--mapping',type=Path,required=True)
    args=parser.parse_args()
    reports=[json.loads(path.read_text()) for path in args.checks]
    mapping=json.loads(args.mapping.read_text())
    cases=[]
    for report in reports:
        assert report['passed'] and not report['input_constraints']
        for filename,expected in report['source_sha256'].items():
            assert digest(ROOT/filename)==expected,filename
        cases.extend(report['cases'])
    keys=[(item['kind'],item['width'],item['mode']) for item in cases]
    assert len(keys)==len(set(keys))
    assert mapping['passed']
    for filename,expected in mapping['source_sha256'].items():
        assert digest(filename)==expected,filename
    report=dict(passed=True,design='按相等输出和末尾局部比较的实际使用情况保留分组结果',
        input_constraints=[],clocked_state_changed=False,complete_outputs_compared=True,
        defaults=dict(p_preserve_equal_output=1,p_preserve_partial_less=1),
        formal_cases=len(cases),four_state_patterns=sum(item['four_state_patterns'] for item in cases),
        source_sha256={name:digest(ROOT/name) for name in ['rtl/common/parallel_unsigned_compare.sv',*BINDINGS]},
        checks=cases,mapping=mapping,report_sha256={str(path):digest(path) for path in [*args.checks,args.mapping]})
    (HERE/'validation.json').write_text(json.dumps(report,ensure_ascii=False,indent=2)+'\n')
    print(json.dumps({key:report[key] for key in ('passed','formal_cases','four_state_patterns')}))


if __name__=='__main__':
    main()
