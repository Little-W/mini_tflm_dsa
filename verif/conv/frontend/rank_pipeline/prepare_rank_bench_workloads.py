#!/usr/bin/env python3
"""从既有性能数据集中选取固定的卷积任务。"""
import json
from pathlib import Path
import sys

ROOT=Path(__file__).resolve().parents[4]
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output
import argparse


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path)
    parser.add_argument('--exact-ar2',action='store_true')
    parser.add_argument('--all-convolutions',action='store_true')
    args=parser.parse_args()
    out,_,_=prepare_output(parser,args.out,'rank_benchmark_workloads',group='conv')
    source=ROOT/('build/verification/performance_s16accum32/workloads_interval2' if args.exact_ar2 else
                 'build/verification/performance_s16accum32/workloads_interval1')
    names={'exact_ar2_conv3x3_s2_96_c3_o8'} if args.exact_ar2 else {'common_dw3x3_s1_48_c8','common_dw3x3_s2_48_c8',
           'supplementary_numeric_depthwise_11x13_c17_o17_s1_p1',
           'supplementary_numeric_depthwise_9x7_c8_o8_s1_p1',
           'supplementary_numeric_conv2d_7x9_c3_o5_s1_p1','common_conv3x3_s2_96_c3_o8'}
    cases=json.loads((source/'conv/workloads.json').read_text())['cases']
    if args.all_convolutions: names={case['name'] for case in cases}
    selected=[case for case in cases if case['name'] in names]
    if {case['name'] for case in selected}!=names: raise RuntimeError('Missing requested workload')
    for kind,entries in [('conv',selected),('gemm',[])]:
        (out/kind).mkdir()
        (out/kind/'workloads.json').write_text(json.dumps({'cases':entries},indent=2)+'\n')
    print('WORKLOAD_DIRECTORY',out,flush=True)


if __name__=='__main__':
    main()
