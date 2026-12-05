#!/usr/bin/env python3
"""逐周期比较窗口合并器与保存的参考实现。"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT=Path(__file__).resolve().parents[3]
HERE=Path(__file__).resolve().parent
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory,tool_environment


def sha(path): return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--backend',choices=('vcs','verilator'),required=True)
    parser.add_argument('--reference',type=Path,default=ROOT/'verif/reference_inputs/int16_engine_snapshot/rtl/npu/dma/window/s16_window_coalesce.sv')
    parser.add_argument('--out',type=Path,default=ROOT/'build/verification/dma_coalesce_candidate_a/comparison')
    parser.add_argument('--vcs',default='vcs')
    parser.add_argument('--container-vcs',default='/home/yusen/synopsys_2024/vcs/W-2024.09-SP1/bin/vcs')
    parser.add_argument('--verilator',default='verilator')
    args=parser.parse_args()
    tool=shutil.which(getattr(args,args.backend))
    if not tool: parser.error(args.backend+' not found')
    tool=Path(tool).resolve();reference=args.reference.resolve()
    if sha(reference)!='3bb1d4febabc47d6160229c40bf58e53d5a98af20730e53ccc77b68976e10000':
        raise ValueError('参考实现摘要不匹配')
    base=resolve_build_directory(args.out);base.mkdir(parents=True,exist_ok=True)
    out=resolve_build_directory(tempfile.mkdtemp(prefix='run-',dir=base));env=tool_environment(out)
    ref_text=reference.read_text()
    if ref_text.count('module s16_window_coalesce #(')!=1: raise ValueError('参考模块声明数量不正确')
    ref_generated=out/'reference.sv'
    ref_generated.write_text(ref_text.replace('module s16_window_coalesce #(',
                                               'module s16_window_coalesce_reference #(',1))
    rtl=ROOT/'rtl/npu/dma/window/s16_window_coalesce.sv';tb=HERE/'tests/tb_coalesce_compare.sv'
    launcher=ROOT/'veri/sim/run_simv_lxc.sh'
    tracked=[reference,rtl,tb,Path(__file__).resolve(),ROOT/'veri/sim/build_paths.py',launcher,tool]
    before={str(p):sha(p) for p in tracked}
    if args.backend=='vcs':
        env['VCS']=str(tool)
        with tool.open('rb') as stream: native=stream.read(4)==b'\x7fELF'
        compiler=str(tool) if native else args.container_vcs
        commands=[['/bin/bash',str(launcher),'/bin/bash','-c','exec "$@"','vcs-compile',compiler,
                   '-full64','-sverilog','-timescale=1ns/1ps','+define+FOUR_STATE','-top','tb_coalesce_compare',
                   '-Mdir='+str(out/'csrc'),'-o',str(out/'simv'),str(rtl),str(ref_generated),str(tb)],
                  ['/bin/bash',str(launcher),str(out/'simv')]]
    else:
        commands=[[str(tool),'--binary','--timing','--assert','--timescale','1ns/1ps','-j','1',
                   '--top-module','tb_coalesce_compare','--Mdir',str(out/'obj'),str(rtl),str(ref_generated),str(tb)],
                  [str(out/'obj/Vtb_coalesce_compare')]]
    for index,command in enumerate(commands):
        try: result=subprocess.run(command,cwd=out,env=env,text=True,capture_output=True,timeout=600)
        except subprocess.TimeoutExpired:
            (out/'failure.json').write_text(json.dumps({'status':'process_state_unconfirmed','step':index})+'\n')
            raise
        text=result.stdout+result.stderr;(out/f'step{index}.log').write_text(text)
        if result.returncode or re.search(r'(?im)^\s*(?:%Warning|Warning(?:-|:)|Fatal:|Error(?:-|:)|.*?:\s*warning:)',text):
            raise RuntimeError('执行失败或存在未审核诊断: '+str(out/f'step{index}.log'))
    expected_positions='ffff' if args.backend=='vcs' else '7fff'
    if not re.search(r'^COALESCE_COMPARE_PASS checks=\d+ positions='+expected_positions+r'$',result.stdout,re.M):
        raise RuntimeError('缺少完整通过标记')
    if before!={str(p):sha(p) for p in tracked}: raise RuntimeError('运行期间输入发生变化')
    (out/'summary.json').write_text(json.dumps({'passed':True,'backend':args.backend,'inputs':before,
        'reference_generated_sha256':sha(ref_generated),'commands':commands},indent=2)+'\n')
    print('COALESCE_COMPARE_PASS backend='+args.backend+' output='+str(out))


if __name__=='__main__': main()
