#!/usr/bin/env python3
"""比较标准前端回归的数值结果与逐条编译诊断。"""
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import sys

ROOT=Path(__file__).resolve().parents[4]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def normalized(warnings,root):
    return Counter(item.replace(str(root)+'/', '<ROOT>/') for item in warnings)


def pass_line(path,marker):
    lines=[line for line in Path(path).read_text().splitlines() if line.startswith(marker)]
    if len(lines)!=1: raise RuntimeError(f'Expected one numerical result in {path}')
    return lines[0]


def compare_warnings(current,reference):
    allowed={f'%Warning-CMPCONST: <ROOT>/rtl/npu/dma/cache/conv_windowed_cache.sv:{line}:{column}: '
             'Comparison is constant due to limited range'
             for line,column in ((1413,29),(1414,25),(1415,26))}
    added=current-reference
    removed=reference-current
    if added or set(removed)!=allowed or any(count!=1 for count in removed.values()):
        raise RuntimeError(f'Diagnostics changed unexpectedly: added={list(added.elements())}, removed={list(removed.elements())}')
    return list(removed.elements())


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--current',type=Path,required=True)
    parser.add_argument('--reference',type=Path,required=True)
    parser.add_argument('--reference-root',type=Path,required=True)
    parser.add_argument('--current-control',type=Path,required=True)
    parser.add_argument('--reference-control',type=Path,required=True)
    parser.add_argument('--out',type=Path)
    args=parser.parse_args()
    current,reference,reference_root=(p.resolve(strict=True) for p in
                                      (args.current,args.reference,args.reference_root))
    paths=sorted(current.glob('rtl_*/rtl_status.json'))
    if len(paths)!=8 or len(list(reference.glob('rtl_*/rtl_status.json')))!=8:
        raise RuntimeError('Expected eight frontend configurations')
    permitted={'rtl/npu/conv/im2col/conv_im2col_frontend.sv',
               'rtl/npu/conv/im2col/request/pipeline/conv_im2col_rank_stage.sv',
               'rtl/npu/dma/cache/conv_windowed_cache.sv',
               'verif/conv/frontend/tools/diagnostics.py','verif/conv/frontend/tools/run_rtl.py'}
    results=[]
    for path in paths:
        other=reference/path.parent.name/'rtl_status.json'
        a,b=json.loads(path.read_text()),json.loads(other.read_text())
        current_scope,reference_scope=a['diagnostic_scope'],b['diagnostic_scope']
        for key in ('top','simulator_kind','simulator_sha256','options','parameters','testbench_sha256'):
            if current_scope[key]!=reference_scope[key]: raise RuntimeError(f'Configuration differs: {path} {key}')
        source_a,source_b=current_scope['configuration_sha256'],reference_scope['configuration_sha256']
        changed={key for key in source_a.keys()|source_b.keys() if source_a.get(key)!=source_b.get(key)}
        if changed!=permitted: raise RuntimeError(f'Unexpected source changes: {changed}')
        warn_a,warn_b=normalized(a['warnings'],ROOT),normalized(b['warnings'],reference_root)
        removed=compare_warnings(warn_a,warn_b)
        result_a=pass_line(a['log'],'RTL_FRONTEND_PASS ')
        result_b=pass_line(b['log'],'RTL_FRONTEND_PASS ')
        if result_a!=result_b or 'jobs=42' not in result_a: raise RuntimeError(f'Numerical result differs: {path}')
        results.append({'configuration':path.parent.name,'result':result_a,'warning_count':sum(warn_a.values()),
                        'removed_diagnostics':removed,
                        'current_status_sha256':sha(path),'reference_status_sha256':sha(other),
                        'source_changes':{key:{'current':source_a[key],'reference':source_b[key]} for key in sorted(changed)}})
    controls=[]
    for path in (args.current_control,args.reference_control):
        data=json.loads((path.resolve(strict=True)/'summary.json').read_text())
        if not data['numerical_passed']: raise RuntimeError('Control numerical test failed')
        controls.append(data)
    if controls[0]['marker']!=controls[1]['marker']: raise RuntimeError('Control result differs')
    control_removed=compare_warnings(normalized(controls[0]['warnings'],ROOT),
                                     normalized(controls[1]['warnings'],reference_root))
    out,_,_=prepare_output(parser,args.out,'frontend_diagnostic_comparison',group='conv')
    (out/'summary.json').write_text(json.dumps({'passed':True,'cases':results,
        'control_result':controls[0]['marker'],'control_warning_count':len(controls[0]['warnings']),
        'control_removed_diagnostics':control_removed,
        'current_suite_status':json.loads((current/'summary.json').read_text())['status'],
        'reference_suite_status':json.loads((reference/'summary.json').read_text())['status'],
        'note':'结果比较不替代标准套件对诊断审核清单的检查。'},indent=2)+'\n')
    print('FRONTEND_DIAGNOSTIC_COMPARISON_PASS',flush=True)


if __name__=='__main__':
    main()
