#!/usr/bin/env python3
"""验证操作数缓存桥的任务选择与读取协议。"""
import argparse
import hashlib
import json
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
    parser.add_argument('--vcs',default='vcs')
    parser.add_argument('--container-vcs',default='/home/yusen/synopsys_2024/vcs/W-2024.09-SP1/bin/vcs')
    parser.add_argument('--verilator',default='verilator')
    parser.add_argument('--out',type=Path,default=ROOT/'build/verification/operand_bridge')
    args=parser.parse_args()
    tool=shutil.which(getattr(args,args.backend))
    if not tool: parser.error(args.backend+' not found')
    tool=Path(tool).resolve();base=resolve_build_directory(args.out)
    if base==(ROOT/'build').resolve(): parser.error('输出不能为build根目录')
    base.mkdir(parents=True,exist_ok=True)
    out=resolve_build_directory(tempfile.mkdtemp(prefix='run-',dir=base));env=tool_environment(out)
    launcher=ROOT/'veri/sim/run_simv_lxc.sh'
    files=[Path(__file__).resolve(),HERE/'tb_operand_bridge.sv',ROOT/'rtl/npu/top/npu_operand_cache_bridge.sv',
           ROOT/'rtl/npu/dma/operand_read_cache.sv',ROOT/'veri/sim/build_paths.py',launcher,tool]
    hashes={str(path):sha(path) for path in files};cases=[]
    for width in (32,64):
        work=out/f'w{width}';work.mkdir()
        if args.backend=='vcs':
            env['VCS']=str(tool)
            with tool.open('rb') as stream: native=stream.read(4)==b'\x7fELF'
            compiler=str(tool) if native else args.container_vcs
            commands=[['/bin/bash',str(launcher),'/bin/bash','-c','exec "$@"','vcs-compile',compiler,
                       '-full64','-sverilog','-timescale=1ns/1ps','-top','tb_operand_bridge',
                       f'-pvalue+tb_operand_bridge.DW={width}','-Mdir='+str(work/'csrc'),
                       '-o',str(work/'simv'),*map(str,files[1:4])],
                      ['/bin/bash',str(launcher),str(work/'simv')]]
        else:
            commands=[[str(tool),'--binary','--timing','--assert','--top-module','tb_operand_bridge',
                       f'-GDW={width}','--Mdir',str(work/'obj'),'-j','1',*map(str,files[1:4])],
                      [str(work/'obj/Vtb_operand_bridge')]]
        for index,command in enumerate(commands):
            try: result=subprocess.run(command,cwd=work,env=env,text=True,capture_output=True,timeout=600)
            except subprocess.TimeoutExpired:
                (out/'failure.json').write_text(json.dumps({'status':'process_state_unconfirmed','width':width})+'\n')
                raise
            text=result.stdout+result.stderr;(work/f'step{index}.log').write_text(text)
            if result.returncode or re.search(r'(?im)^\s*(?:%Warning|Warning(?:-|:)|Fatal:|Error(?:-|:)|.*?:\s*warning:)',text):
                raise RuntimeError(f'执行失败或存在未审核诊断：{work / f"step{index}.log"}')
        if len(re.findall(r'^OPERAND_BRIDGE_PASS width='+str(width)+r' checks=14 commands=\d+$',result.stdout,re.M))!=1:
            raise RuntimeError('缺少完整通过标记：'+str(work))
        cases.append({'width':width,'commands':commands,'log_sha256':sha(work/'step1.log')})
    if hashes!={str(path):sha(path) for path in files}: raise RuntimeError('测试期间输入发生变化')
    (out/'summary.json').write_text(json.dumps({'passed':True,'backend':args.backend,'inputs':hashes,'cases':cases},indent=2)+'\n')
    print(f'OPERAND_BRIDGE_REGRESSION_PASS backend={args.backend} output={out}')


if __name__=='__main__': main()
