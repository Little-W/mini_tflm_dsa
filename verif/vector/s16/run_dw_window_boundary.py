#!/usr/bin/env python3
"""验证 INT16 深度卷积窗口、边界与取消后的恢复。"""
import argparse
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import re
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


def build_diagnostics(text):
    lines=text.splitlines();result=[]
    for index,line in enumerate(lines):
        if line.startswith(('%Warning','%Error')):
            result.append((line,lines[index+1].strip() if index+1<len(lines) else ''))
        elif line.startswith(('-Info:','%Info')) or re.search(r'\b(?:warning|error|fatal):',line,re.I):
            result.append((line,''))
    return result


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',default='build/verification/s16_dw_window_boundary')
    parser.add_argument('--verilator',default='verilator')
    parser.add_argument('--jobs',type=int,default=1)
    choice=parser.add_mutually_exclusive_group()
    choice.add_argument('--case',type=int,choices=range(10))
    choice.add_argument('--all-cases',action='store_true')
    parser.add_argument('--coalesce',type=int,choices=(0,1),default=1)
    parser.add_argument('--require-stalls',action='store_true')
    parser.add_argument('--candidate-bridge',type=Path)
    parser.add_argument('--candidate-dma',type=Path)
    parser.add_argument('--diagnostic-review',type=Path)
    args=parser.parse_args();out=resolve_build_directory(args.out)
    if out==(ROOT/'build').resolve():parser.error('输出目录不得为build根目录')
    tool=shutil.which(args.verilator)
    if not tool or args.jobs<1:parser.error('需要Verilator和正整数并发数')
    if bool(args.candidate_bridge)!=bool(args.candidate_dma):parser.error('必须同时提供两个候选源码文件')
    out.mkdir(parents=True,exist_ok=True);folder=Path(tempfile.mkdtemp(prefix='run-',dir=out))
    env=tool_environment(folder);env['CCACHE_DISABLE']='1';commands=[]
    print('Output:',folder,flush=True)
    def run_checked(cmd,path,timeout):
        if shutil.disk_usage(ROOT).free < 2*1024**3:raise RuntimeError('可用空间不足2 GiB')
        with path.open('x') as log:
            process=subprocess.Popen(cmd,cwd=folder,env=env,stdout=log,stderr=subprocess.STDOUT,start_new_session=True)
            elapsed=0
            while True:
                try:return process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    elapsed+=10
                    if shutil.disk_usage(ROOT).free < 2*1024**3 or elapsed>=timeout:
                        os.killpg(process.pid,signal.SIGTERM);process.wait()
                        raise RuntimeError('可用空间不足或运行超时，已停止当前进程')
    def execute(cmd,name):
        cmd=list(map(str,cmd));commands.append(cmd)
        path=folder/(name+'.log')
        status=run_checked(cmd,path,1800)
        if status:raise RuntimeError(f'{name} exited {status}; see {folder / (name+".log")}')
        return path.read_text()
    try:
        catalog=module_catalog(ROOT)
        sources=[catalog[x] for x in ('vector_engine','s16_dw_backend','s16_spatial_qualification')]
        sources += [HERE/'engine/vector_engine_dma_top.sv',HERE/'dw_window_boundary_stalls.sv',
                    HERE/'engine/shared_quant_model.sv',ROOT/'verif/reference_inputs/s16_address_prefetch_observer.sv']
        sources=observers(with_dependencies(sources,ROOT),ROOT)
        if args.candidate_bridge:
            mapping={ROOT/'rtl/npu/conv/vector/s16_output_dma_bridge.sv':args.candidate_bridge.resolve(),
                     ROOT/'rtl/npu/dma/block/axi_dual_block_dma.sv':args.candidate_dma.resolve()}
            for source,candidate in mapping.items():
                if sources.count(source)!=1 or not candidate.is_file():raise RuntimeError(f'候选源码无效: {candidate}')
            sources=[mapping.get(source,source) for source in sources]
        tracked=input_files(sources,ROOT,[ROOT/'include',HERE,ROOT/'rtl/npu/ps_compact'])
        tracked += [HERE/'dw_window_boundary_main.cpp',HERE/'engine/main.cpp',HERE/'engine/reference.c',
                    HERE/'engine/reference_add.c',*HERE.joinpath('engine').glob('*.h'),ROOT/'verif/conv/npu/simulator.vlt',
                    Path(__file__).resolve(),Path(tool).resolve()]
        backend=Path(tool).resolve().parent/'verilator_bin'
        if backend.is_file():tracked.append(backend)
        for executable in ('gcc','g++','ar','make'):
            path=shutil.which(executable)
            if not path:raise RuntimeError(f'缺少工具: {executable}')
            tracked.append(Path(path).resolve())
        tracked=list(dict.fromkeys(p.resolve() for p in tracked))
        digest=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
        before={str(p):digest(p) for p in tracked}
        (folder/'inputs_before.json').write_text(json.dumps(before,indent=2)+'\n')
        objects=[]
        for i,name in enumerate(('reference.c','reference_add.c')):
            obj=folder/f'reference_{i}.o';execute(['gcc','-std=c11','-O2','-c',HERE/'engine'/name,'-o',obj],f'compile_{i}');objects.append(obj)
        lib=folder/'libreference.a';execute(['ar','rcs',lib,*objects],'archive')
        build_cmd=[tool,'--cc','--exe',HERE/'dw_window_boundary_main.cpp','-LDFLAGS',lib,
                 '-CFLAGS','-std=c++20 -O0 -DTEST_TILE_SIZE=16 -DTEST_BUS_WIDTH=64',
                 '--build','-j',args.jobs,'--Mdir',folder/'obj','--output-split','10000',
                 '--output-split-cfuncs','1000','-Wno-fatal','--assert','--timescale','1ns/1ps',
                 '--top-module','vector_engine_dma_top',f'-I{ROOT}/include',f'-I{HERE}',
                 f'-I{ROOT}/rtl/npu/ps_compact','-DGEMPACT_PS_COMPRESS=1','-DGEMMORA_PS_POOL_BYTES=49152',
                 '-DGEMMORA_PS_FORCE_RAW=1','-GTILE=16','-GPE_COUNT=8','-GBUS_WIDTH=64','-GWINDOW_LANES=8',
                 '-GCACHE_SETS=16','-GCACHE_LINE_BYTES=128',f'-GS16_WINDOW_COALESCE={args.coalesce}',
                  '-GSHARED_STORAGE_ENABLE=1','-GSHARED_BANK_BYTES=8192','-GSHARED_BANK_COUNT=7',
                  '-GSHARED_IA_BANKS=1','-GREGISTER_DMA_BUS_ERROR=1',ROOT/'verif/conv/npu/simulator.vlt',*sources]
        normalized=[str(value).replace(str(folder),'${OUT}') for value in build_cmd]
        (folder/'build_command.json').write_text(json.dumps(normalized,indent=2)+'\n')
        build_text=execute(build_cmd,'build')
        diagnostics=build_diagnostics(build_text)
        review_path=args.diagnostic_review.resolve() if args.diagnostic_review else None
        review_hash=digest(review_path) if review_path else None
        if diagnostics:
            if review_path is None:raise RuntimeError('存在未经审核的构建诊断')
            review=json.loads(review_path.read_text())
            input_identity=hashlib.sha256(json.dumps(before,sort_keys=True,separators=(',',':')).encode()).hexdigest()
            command_identity=hashlib.sha256(json.dumps(normalized,separators=(',',':')).encode()).hexdigest()
            if review.get('input_set_sha256')!=input_identity or review.get('build_command_sha256')!=command_identity:
                raise RuntimeError('诊断审核的输入摘要或构建参数不匹配')
            if Counter(diagnostics)!=Counter((item['message'],item['detail']) for item in review['diagnostics']):
                raise RuntimeError('构建诊断与审核记录不完全一致')
        cases=list(range(10)) if args.all_cases else [args.case]
        results=[]
        for case in cases:
            command=[str(folder/'obj/Vvector_engine_dma_top')]
            if case is not None:command.append(str(case))
            if args.require_stalls:command.append('+REQUIRE_STALLS')
            commands.append(command)
            name='run' if case is None else f'case_{case}'
            status=run_checked(command,folder/(name+'.log'),300)
            output=(folder/(name+'.log')).read_text()
            marker=('DW_WINDOW_BOUNDARY_PASS cases=3' if case is None else f'DW_WINDOW_SINGLE_PASS case={case}')
            coverage=re.findall(r'^DW_WINDOW_COVERAGE ar_stalls=(\d+) aw_stalls=(\d+) w_stalls=(\d+) page_before=(\d+) page_after=(\d+)$',output,re.MULTILINE)
            passed=(status==0 and output.splitlines().count(marker)==1 and len(coverage)==1 and
                    (not args.require_stalls or min(map(int,coverage[0]))>0))
            results.append({'case':case,'returncode':status,'passed':passed,'coverage':coverage[0] if coverage else None})
            print(f'CASE {case} returncode={status} passed={passed}',flush=True)
        unchanged=all(p.is_file() and digest(p)==before[str(p)] for p in tracked)
        unchanged=unchanged and (review_path is None or review_path.is_file() and digest(review_path)==review_hash)
        report={'passed':all(r['passed'] for r in results) and unchanged,'cases':results,
                'configuration':{'coalesce':args.coalesce,'cache_sets':16,'cache_line_bytes':128,
                                 'bank_bytes':8192,'bank_count':7,'pe_count':8,'bus_width':64},
                 'inputs_unchanged':unchanged,'input_sha256':before,'diagnostic_review_sha256':review_hash}
        (folder/'summary.json').write_text(json.dumps(report,indent=2)+'\n')
        return 0 if report['passed'] else 1
    except (OSError,RuntimeError) as exc:
        print(f'FAIL: {exc}',file=sys.stderr);return 1
    finally:
        (folder/'commands.json').write_text(json.dumps(commands,indent=2)+'\n')


if __name__=='__main__':raise SystemExit(main())
