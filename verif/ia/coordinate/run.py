#!/usr/bin/env python3
"""检查输入加载器候选提示与坐标准备结果的复用。"""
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


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def launcher_command(vcs_home,arguments):
    """通过共享启动器在VCS的执行环境中运行工具。"""
    return ['/bin/bash',str(ROOT/'veri/sim/run_simv_lxc.sh'),'/bin/bash','-c',
            'export VCS_HOME="$1"; shift; exec "$@"','vcs-tool',vcs_home,
            *[str(item) for item in arguments]]


def simulation_command(binary):
    return ['/bin/bash',str(ROOT/'veri/sim/run_simv_lxc.sh'),str(binary)]


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path,default=ROOT/'build/verification/ia/coordinate')
    parser.add_argument('--backend',choices=('vcs','verilator'),required=True)
    parser.add_argument('--vcs',default='vcs')
    parser.add_argument('--vcs-home')
    parser.add_argument('--container',default='almalinux8')
    parser.add_argument('--container-user',default='yusen')
    parser.add_argument('--timeout',type=int,default=600)
    parser.add_argument('--verilator',default='verilator')
    args=parser.parse_args()
    if args.timeout<1: parser.error('timeout must be positive')
    names=('vcs',) if args.backend=='vcs' else ('verilator',)
    tools={}
    for name in names:
        path=shutil.which(getattr(args,name))
        if not path: parser.error(f'{name} not found')
        tools[name]=Path(path).resolve()
    native_vcs=False
    if args.backend=='vcs':
        with tools['vcs'].open('rb') as stream: native_vcs=stream.read(4)==b'\x7fELF'
    parent=resolve_build_directory(args.out)
    if parent==(ROOT/'build').resolve(): parser.error('输出不能为build根目录')
    parent.mkdir(parents=True,exist_ok=True)
    out=resolve_build_directory(tempfile.mkdtemp(prefix='run-',dir=parent));env=tool_environment(out)
    if args.backend=='vcs':
        vcs_home=(args.vcs_home or env.get('VCS_HOME') or
                  (str(tools['vcs'].parent.parent) if native_vcs else '/home/yusen/synopsys_2024/vcs/W-2024.09-SP1'))
        env.update(VCS=str(tools['vcs']),VCS_HOME=vcs_home,
                   VCS_LXC_CONTAINER=args.container,VCS_LXC_USER=args.container_user)
    sources=[Path(__file__).resolve(),HERE/'tb_candidate_hint.sv',HERE/'tb_prepare_reuse.sv',
             ROOT/'rtl/npu/loaders/ia/ia_candidate_hint.sv',
             ROOT/'rtl/npu/conv/im2col/prepare/coordinate_prepare_transaction.sv',
             ROOT/'rtl/npu/conv/im2col/prepare/parallel_position_prepare.sv',
             ROOT/'rtl/npu/conv/im2col/prepare/parallel_reduction_prepare.sv',
             ROOT/'veri/sim/build_paths.py',ROOT/'veri/sim/run_simv_lxc.sh']
    hashes={str(path.relative_to(ROOT)):digest(path) for path in sources}
    tool_hash={name:digest(path) for name,path in tools.items()}
    runs=[]
    def run_command(command,work,log):
        try:
            result=subprocess.run(command,cwd=work,env=env,text=True,capture_output=True,timeout=args.timeout)
        except subprocess.TimeoutExpired:
            if args.backend=='vcs':
                (out/'failure.json').write_text(json.dumps({'passed':False,
                    'container_process_status':'unconfirmed_after_timeout','log':str(log)},indent=2)+'\n')
            raise
        text=result.stdout+result.stderr
        log.write_text(text)
        if result.returncode or re.search(r'(?im)^\s*(?:%Warning|Warning(?:-|:)|.*?:\s*warning:)',text):
            raise RuntimeError(f'执行失败或存在未审核诊断：{log}')
        return result

    if args.backend=='vcs':
        (out/'tmp').mkdir(exist_ok=True)
        def vcs_environment(arguments):
            return launcher_command(vcs_home,arguments)
        audit=['/bin/sh','-c', 'sha256sum "$VCS_HOME/bin/vcs" "$VCS_HOME/linux64/bin/vcs1" '
               '"$VCS_HOME/linux64/lib/libvirsim.so" "$(command -v gcc)" "$(command -v g++)"']
        before=run_command(vcs_environment(audit),out,out/'vcs_inputs_before.log').stdout
        audit_entries=re.findall(r'^([0-9a-f]{64})\s+(.+)$',before,re.M)
        if len(audit_entries)!=5 or len({path for _,path in audit_entries})!=5:
            raise RuntimeError('容器工具摘要不完整')
        container_hash={path:sha for sha,path in audit_entries}
        compiler=str(tools['vcs']) if native_vcs else vcs_home+'/bin/vcs'
        for name,command in (('vcs_version',[compiler,'-ID']),
                             ('gcc_version',['gcc','--version']),('gxx_version',['g++','--version'])):
            run_command(vcs_environment(command),out,out/(name+'.log'))
    for top,marker,count in (('tb_candidate_hint','IA_CANDIDATE_HINT_PASS',24 if args.backend=='vcs' else 23),
                             ('tb_prepare_reuse','IA_PREPARE_REUSE_PASS',11)):
        work=out/top;work.mkdir()
        rtl=([sources[1],sources[3]] if top=='tb_candidate_hint' else [sources[2],*sources[3:7]])
        if args.backend=='vcs':
            commands=[vcs_environment([compiler,'-full64','-sverilog','-timescale=1ns/1ps',
                       '+define+FOUR_STATE','-top',top,'-Mdir='+str(work/'csrc'),'-o',str(work/'simv'),*rtl]),
                      simulation_command(work/'simv')]
        else:
            commands=[[str(tools['verilator']),'--binary','--timing','--assert','--timescale','1ns/1ps',
                       '--top-module',top,'--Mdir',str(work/'obj'),'-j','1',*map(str,rtl)],
                      [str(work/'obj'/('V'+top))]]
        for index,command in enumerate(commands):
            result=run_command(command,work,work/f'step{index}.log')
        if len(re.findall(r'^'+marker+r' checks='+str(count)+r'$',result.stdout,re.M))!=1:
            raise RuntimeError(f'测试结果不完整：{work}')
        runs.append(dict(top=top,checks=count,commands=commands))
    if args.backend=='vcs':
        after=run_command(vcs_environment(audit),out,out/'vcs_inputs_after.log').stdout
        if before!=after: raise RuntimeError('VCS工具或运行库发生变化')
    if hashes!={str(path.relative_to(ROOT)):digest(path) for path in sources} or \
       tool_hash!={name:digest(path) for name,path in tools.items()}:
        raise RuntimeError('测试期间源码或工具发生变化')
    (out/'summary.json').write_text(json.dumps(dict(passed=True,backend=args.backend,runs=runs,
        source_sha256=hashes,tool_sha256=tool_hash,
        vcs_execution=('native' if native_vcs else 'container') if args.backend=='vcs' else None,
        vcs_input_sha256=container_hash if args.backend=='vcs' else None),indent=2)+'\n')
    print(f'IA_COORDINATE_PASS backend={args.backend} cases={len(runs)} output={out}')


if __name__=='__main__':
    main()
