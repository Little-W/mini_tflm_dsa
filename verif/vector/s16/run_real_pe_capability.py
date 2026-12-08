#!/usr/bin/env python3
"""在真实 NPU 顶层验证向量和 INT16 空间运算能力寄存器。"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile

sys.dont_write_bytecode=True
ROOT=Path(__file__).resolve().parents[3]
HERE=Path(__file__).resolve().parent
sys.path[:0]=[str(HERE),str(ROOT/'scripts/rtl'),str(ROOT/'veri/sim')]
from run import module_catalog,observers
from source_files import input_files,with_dependencies
from build_paths import resolve_build_directory,tool_environment


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',default='build/verification/s16_real_pe_capability')
    parser.add_argument('--verilator',default='verilator')
    parser.add_argument('--jobs',type=int,default=1)
    parser.add_argument('--pe-count',type=int,choices=(8,16),default=16)
    args=parser.parse_args();out=resolve_build_directory(args.out);tool=shutil.which(args.verilator)
    if out==(ROOT/'build').resolve() or args.jobs<1 or not tool:parser.error('需要独立输出目录、正整数并发数及Verilator')
    out.mkdir(parents=True,exist_ok=True);folder=Path(tempfile.mkdtemp(prefix='run-',dir=out))
    env=tool_environment(folder);env['CCACHE_DISABLE']='1';commands=[]
    print('Output:',folder,flush=True)
    digest=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
    def execute(command,name,timeout=1800):
        command=list(map(str,command));commands.append(command)
        if shutil.disk_usage(ROOT).free<2*1024**3:raise RuntimeError('可用空间不足2 GiB')
        with (folder/(name+'.log')).open('x') as log:
            process=subprocess.Popen(command,cwd=folder,env=env,stdout=log,stderr=subprocess.STDOUT,start_new_session=True)
            elapsed=0
            while True:
                try:code=process.wait(timeout=10);break
                except subprocess.TimeoutExpired:
                    elapsed+=10
                    if shutil.disk_usage(ROOT).free<2*1024**3 or elapsed>=timeout:
                        os.killpg(process.pid,signal.SIGTERM);process.wait();raise RuntimeError('可用空间不足或运行超时')
        if code:raise RuntimeError(f'{name}退出码{code}，请查看日志')
    report={'passed':False}
    try:
        catalog=module_catalog(ROOT)
        sources=[catalog['npu_axil_top'],catalog['s16_status_capture'],HERE/'s16_real_pe_capability_tb.sv']
        sources=observers(with_dependencies(sources,ROOT),ROOT)
        includes=[ROOT/'include',HERE,ROOT/'rtl/npu/ps_compact'];config=ROOT/'verif/conv/npu/simulator.vlt'
        tool_path=Path(tool).resolve();backend=tool_path.parent/'verilator_bin'
        extras=[config,Path(__file__).resolve(),HERE/'run.py',ROOT/'scripts/rtl/source_files.py',
                ROOT/'verif/monitors/support/sources.py',ROOT/'veri/sim/build_paths.py',tool_path]
        if backend.is_file():extras.append(backend)
        tracked=input_files([*sources,*extras],ROOT,includes)
        before={str(p.resolve()):digest(p.resolve()) for p in tracked};(folder/'inputs_before.json').write_text(json.dumps(before,indent=2)+'\n')
        execute([tool,'--binary','--timing','-sv','-CFLAGS','-std=c++20 -O0','--build','-j',args.jobs,'--Mdir',folder/'obj',
                 '--output-split','10000','--output-split-cfuncs','1000','-Wno-fatal','--assert','--timescale','1ns/1ps',
                 '--top-module','s16_real_pe_capability_tb',f'-GTB_PE_COUNT={args.pe_count}',*[f'-I{p}' for p in includes],
                 '-DGEMPACT_PS_COMPRESS=1','-DGEMMORA_PS_POOL_BYTES=49152','-DGEMMORA_PS_FORCE_RAW=1',config,*sources],'build')
        binary=folder/'obj/Vs16_real_pe_capability_tb';execute([binary],'run',300)
        text=(folder/'run.log').read_text();lines=text.splitlines()
        vector='013108ff' if args.pe_count==8 else '013110ff'
        s16='00000003' if args.pe_count==8 else '00000000'
        markers=[f'S16_REAL_PE_CAPABILITY_PASS pe={args.pe_count} vector={vector} s16={s16} held_cycles=5']
        if any(lines.count(marker)!=1 for marker in markers):raise RuntimeError('未找到完整结果记录')
        after={name:digest(Path(name)) for name in before};(folder/'inputs_after.json').write_text(json.dumps(after,indent=2)+'\n')
        report={'passed':before==after,'inputs_unchanged':before==after,'executable_sha256':digest(binary),
                'warning_count':sum(line.startswith('%Warning') for line in (folder/'build.log').read_text().splitlines()),
                'pe_count':args.pe_count,'vector_capability':vector,'s16_capability':s16}
        if not report['passed']:raise RuntimeError('验证输入在运行期间发生变化')
        print('PASS:',json.dumps(report,ensure_ascii=False),flush=True);return 0
    except (OSError,RuntimeError) as error:
        report['error']=str(error);print('FAIL:',error,file=sys.stderr);return 1
    finally:
        (folder/'summary.json').write_text(json.dumps(report,indent=2)+'\n')
        (folder/'commands.json').write_text(json.dumps(commands,indent=2)+'\n')


if __name__=='__main__':raise SystemExit(main())
