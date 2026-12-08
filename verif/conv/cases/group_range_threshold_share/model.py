#!/usr/bin/env python3
"""核对通道范围阈值共享的四态逻辑和前端参数边界。"""
import argparse
import hashlib
import itertools
import json
from pathlib import Path
import re
import sys

ROOT=Path(__file__).resolve().parents[4]
GROUP=Path('rtl/npu/conv/im2col/stream/group_ranges/conv_im2col_group_ranges.sv')
INTERVAL=Path('rtl/npu/conv/im2col/stream/group_ranges/conv_channel_outside_interval.sv')
WRAP=Path('rtl/npu/conv/im2col/stream/group_ranges/conv_channel_wrap_threshold.sv')
COMPARE=Path('rtl/npu/conv/im2col/stream/group_ranges/conv_channel_range_compare.sv')
VALUES=('0','1','x','z')


def and4(a,b):
    if '0' in (a,b):return '0'
    return '1' if a==b=='1' else 'x'


def or4(*args):
    if '1' in args:return '1'
    return '0' if all(v=='0' for v in args) else 'x'


def ne4(a,b):
    return ('1' if a!=b else '0') if a in ('0','1') and b in ('0','1') else 'x'


def normalized(path):return re.sub(r'\s+','',re.sub(r'//[^\n]*','',path.read_text()))


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reference-root',type=Path,default=ROOT)
    parser.add_argument('--candidate-root',type=Path,required=True)
    parser.add_argument('--out',type=Path,required=True)
    args=parser.parse_args();ref=args.reference_root.resolve();cand=args.candidate_root.resolve()
    paths=[ref/GROUP,ref/INTERVAL,ref/WRAP,ref/COMPARE,cand/GROUP,Path(__file__).resolve()]
    sha=lambda p:hashlib.sha256(Path(p).read_bytes()).hexdigest()
    before={str(p):sha(p) for p in paths}
    texts={str(p):normalized(p) for p in paths[:-1]}
    required={
      str(ref/GROUP):['conv_channel_range_compare#(',"assignremaining_before_step=1'b0;",'assignremaining_before_step=remaining[p_range_low_w-1:0]<p_range_low_w\'(step);'],
      str(ref/INTERVAL):['assigno_outside=before_step||(i_remaining_low>p_width\'(p_step+p_lane));'],
      str(ref/WRAP):["assigno_wrap=1'b0;",'assigno_wrap=i_channel_low>p_width\'((1<<p_width)-p_step-1);'],
      str(ref/COMPARE):['assigno_allowed=i_high_nonzero||((i_remaining_borrow&&i_channel_high_last)!=(channel_wrap_threshold&&i_channel_high_last))||outside_interval;'],
      str(cand/GROUP):['assignremaining_greater[threshold]=remaining[p_range_low_w-1:0]>p_range_low_w\'(threshold);',
        'assignrange_allowed=remaining_high_nonzero||((remaining[p_range_low_w]&&channel_high_last)!=channel_wrap[step])||remaining_before_step||remaining_greater[step+lane];',
        "assignchannel_wrap[step]=1'b0;", "assignremaining_before_step=1'b0;",
        'assignremaining_before_step=remaining[p_range_low_w-1:0]<p_range_low_w\'(step);',
        'assignchannel_wrap[step]=channel_high_last&&i_channel[p_range_low_w-1:0]>p_range_low_w\'((1<<p_range_low_w)-step-1);']}
    for name,fragments in required.items():
        for fragment in fragments:
            if fragment not in texts[name]:raise RuntimeError('待证明的RTL表达式已变化: '+name+' '+fragment)
    for name in (str(ref/GROUP),str(cand/GROUP)):
        for fragment in ('assignselected_range[lane][step]=i_chunk_selected[step]&&range_allowed;',
          'assigntransfer_range_candidate[step][lane]=reaches_group_end?o_next_range[0][lane]:range_allowed;',
          'assigno_next_range[source][lane]=|selected_range[lane];'):
            if fragment not in texts[name]:raise RuntimeError('范围结果选择已变化: '+name+' '+fragment)
    checks=0
    for high,borrow,last,wrap,before_step,greater in itertools.product(VALUES,repeat=6):
        original=or4(high,ne4(and4(borrow,last),and4(wrap,last)),or4(before_step,greater))
        shared=or4(high,ne4(and4(borrow,last),and4(last,wrap)),before_step,greater)
        if original!=shared:raise AssertionError((high,borrow,last,wrap,before_step,greater,original,shared))
        checks+=1
    boundary_checks=0
    for lanes in range(1,17):
        saved=4 if lanes<=4 else 1<<(lanes-1).bit_length()
        width=(lanes+saved).bit_length();limit=1<<width
        if not (saved>=lanes and lanes+saved<limit and 0<width<16):raise AssertionError((lanes,saved,width))
        for step in range(lanes+1):
            for lane in range(saved+1):
                threshold=step+lane
                for low in range(limit):
                    old=(False if step==0 else low<step) or low>(threshold%limit)
                    new=(False if step==0 else low<step) or low>threshold
                    if old!=new:raise AssertionError((lanes,step,lane,low))
                    boundary_checks+=1
    if before!={str(p):sha(p) for p in paths}:raise RuntimeError('证明期间输入发生变化')
    args.out.parent.mkdir(parents=True,exist_ok=True)
    if args.out.exists():raise FileExistsError(args.out)
    args.out.write_text(json.dumps({'passed':True,'four_state_cases':checks,
      'parameter_boundary_cases':boundary_checks,'lanes':list(range(1,17)),
      'method':'四态逻辑恒等式、RTL表达式约束及参数边界枚举', 'inputs':before},indent=2,ensure_ascii=False)+'\n')
    print(f'RANGE_FOUR_STATE_MODEL_PASS cases={checks} boundary_cases={boundary_checks}')


if __name__=='__main__':main()
