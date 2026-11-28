#!/usr/bin/env python3
"""汇总提前请求覆盖范围和清空条件的完整状态证明与实际映射。"""
import argparse
import hashlib
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reports', type=Path, required=True)
    args = parser.parse_args()
    reports = args.reports.resolve()
    paths = dict(pipeline=reports/'production_equivalence/summary.json',
                 control=reports/'production_control/summary.json',
                 mapping=reports/'production_mapping/summary.json')
    results = {name:json.loads(path.read_text()) for name,path in paths.items()}
    for name in ('pipeline','control'):
        assert results[name]['passed']
        for filename, expected in results[name]['source_sha256'].items():
            assert digest(filename)==expected,(name,filename)
    current = results['mapping']['current']
    assert current['graph_complete'] and current['all_inputs_and_state_to_register_depth']<=10
    assert current['paths']['i_tile_commit_to_port.lookahead_preissued_D']==1
    source_files = [ROOT/'rtl/npu/conv'/name for name in (
        'conv_im2col_row_lookahead.sv','conv_im2col_request_pipeline.sv',
        'conv_im2col_request_preissued.sv')]
    report = dict(passed=True,design='提前请求范围先计算，四项清空条件在最终一级合并',
        input_constraints=[],clocked_state_changed=False,public_cycles_changed=False,
        functional_reference_revision='6a0a78342e1ccfe2ac1f97d0855dfe96f43a2101',
        complete_pipeline_formal_cases=len(results['pipeline']['formal']),
        complete_pipeline_compared_bits=sum(item['compared_bits'] for item in results['pipeline']['formal']),
        complete_pipeline_four_state_checks=sum(item['checks'] for item in results['pipeline']['four_state']),
        control_formal_cases=len(results['control']['results']),
        control_exhaustive_four_state_patterns=sum(item['four_state_patterns'] for item in results['control']['results']),
        source_sha256={str(path.relative_to(ROOT)):digest(path) for path in source_files},
        report_sha256={name:digest(path) for name,path in paths.items()},results=results)
    (HERE/'preissued_validation.json').write_text(json.dumps(report,ensure_ascii=False,indent=2)+'\n')
    print(json.dumps({key:report[key] for key in ('passed','complete_pipeline_formal_cases',
        'complete_pipeline_compared_bits','complete_pipeline_four_state_checks',
        'control_formal_cases','control_exhaustive_four_state_patterns')},ensure_ascii=False))


if __name__=='__main__':
    main()
