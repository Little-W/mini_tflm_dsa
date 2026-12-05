#!/usr/bin/env python3
"""Test page splitting, ordered responses, and GEMM bus-error recovery."""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys
import tempfile

HERE=Path(__file__).resolve().parent
ROOT=HERE.parents[2]
sys.dont_write_bytecode=True
PATHS=runpy.run_path(str(ROOT/'veri/sim/build_paths.py'))

def command(args,log):
    with log.open('w') as stream:
        subprocess.run([str(x) for x in args],cwd=log.parent,env=PATHS['tool_environment'](log.parent),
                       stdout=stream,stderr=subprocess.STDOUT,check=True)

def page_guard(out,verilator):
    out.mkdir(parents=True,exist_ok=True)
    sources=[ROOT/'rtl/npu/conv/axi_read/conv_axi_read_guard.sv',ROOT/'rtl/npu/dma/block/axi_write_page_guard.sv',
             HERE/'dma_page_guard_top.sv',HERE/'main.cpp']
    sources=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies'](sources,ROOT)
    command([verilator,'--cc','--exe','--assert','-Wall','-Wno-fatal','--top-module','dma_page_guard_top',
             '--Mdir',out/'obj','-CFLAGS','-std=c++20 -O1',*sources],out/'compile.log')
    command(['make','-C',out/'obj','-f','Vdma_page_guard_top.mk','-j1','OPT_FAST=-O1','OPT_SLOW=-O0'],out/'make.log')
    command([out/'obj/Vdma_page_guard_top'],out/'run.log')
    text=(out/'run.log').read_text()
    if 'DMA_PAGE_GUARD_PASS' not in text:raise RuntimeError(text)
    return {'summary':text.strip(),'source_sha256':{str(p.relative_to(ROOT)):hashlib.sha256(p.read_bytes()).hexdigest() for p in sources}}

def npu_errors(out,verilator):
    out.mkdir(parents=True,exist_ok=True)
    spec=importlib.util.spec_from_file_location('conv_npu_tests',ROOT/'verif/conv/npu/run.py')
    tests=importlib.util.module_from_spec(spec)
    sys.path.insert(0,str(ROOT/'verif/conv/npu'))
    spec.loader.exec_module(tests)
    tasks=[]
    for name,kind in [('cross_page',0),('read_error',1),('read_recovery',0),('write_error',2),('write_recovery',0)]:
        d=out/name;d.mkdir(exist_ok=True)
        command([sys.executable,ROOT/'veri/top_regression/gen_mem.py','--out_dir',d,'--size',16,
                 '--ia_cache_blocks',4,'--ps_frame_count',16,'--mem_words',tests.WORDS,
                 '--K',1,'--N',7,'--M',4,'--lhs_dtype',2,'--dataflow_mode',0,
                 '--per_channel','--random','--random_quant','--tight_strides','--seed',789],d/'generate.log')
        words=[int(v,16) for v in (d/'config.mem').read_text().split()]
        if len(words)!=32:raise RuntimeError('生成的GEMM配置必须包含32个字')
        cfg=words+[0]*32
        if (cfg[1],cfg[3],cfg[4],cfg[5],cfg[8],cfg[12],cfg[13],cfg[28])!=(16,1,7,4,0,1,1,0):
            raise RuntimeError('生成的GEMM配置与跨页测试不一致')
        initial=tests.load_sparse(d/'init.mem');golden=tests.load_sparse(d/'golden.mem')
        original=bytes(initial);expected=bytes(golden)
        lengths={14:(cfg[3]-1)*cfg[18]+cfg[4]*2,
                 15:(cfg[5]-1)*cfg[19]+cfg[4],17:(cfg[3]-1)*cfg[20]+cfg[5]}
        if tuple(lengths.values())!=(14,28,4):raise RuntimeError('跨页测试张量长度不符')
        if any(cfg[field]+length>len(initial) for field,length in lengths.items()):
            raise RuntimeError('生成器张量地址超出测试内存')
        output_address=0x32000 if kind==2 else 0x30fff
        regions=sorted((address,address+count) for address,count in
                       [(0x10ffd,lengths[14]),(0x20ffd,lengths[15]),(output_address,lengths[17]),
                        (cfg[16],4*cfg[5]),(cfg[24],4*cfg[5]),(cfg[25],4*cfg[5])])
        if (regions[0][0]<=0 or regions[-1][1]>tests.WORDS*4 or
                any(left[1]>right[0] for left,right in zip(regions,regions[1:]))):
            raise RuntimeError('GEMM测试的内存区域越界或重叠')
        old_output=cfg[17];golden[old_output:old_output+lengths[17]]=initial[old_output:old_output+lengths[17]]
        for field,address,count in [(14,0x10ffd,lengths[14]),(15,0x20ffd,lengths[15]),
                                    (17,output_address,lengths[17])]:
            old=cfg[field];initial[address:address+count]=original[old:old+count]
            golden[address:address+count]=expected[old:old+count];cfg[field]=address
        accumulators=tests.gemm_accumulators(cfg,initial)
        generated_acc=[int(value,16) for value in (d/'acc.mem').read_text().split()]
        if generated_acc!=[value&0xffffffff for value in accumulators]:
            raise RuntimeError('重定位后的累加结果与生成器结果不一致')
        expected_output=bytearray()
        for col,value in enumerate(accumulators):
            mult=int.from_bytes(initial[cfg[24]+4*col:cfg[24]+4*col+4],'little',signed=True)
            shift=int.from_bytes(initial[cfg[25]+4*col:cfg[25]+4*col+4],'little',signed=True)
            value=tests.cmsis_nn_requantize(value,mult,shift)+tests.signed32(cfg[23])
            value=max(tests.signed32(cfg[26]),min(tests.signed32(cfg[27]),value))
            expected_output.append(value&0xff)
        if expected_output!=expected[old_output:old_output+lengths[17]]:
            raise RuntimeError('独立GEMM结果与生成器输出不一致')
        golden[output_address:output_address+lengths[17]]=expected_output
        tests.accumulator_mem(d/'acc.mem',accumulators)
        if kind==1:golden=bytearray(initial)
        cfg[52]=3 if kind else 0;cfg[53]=kind
        cfg[63]=1 if name=='cross_page' else 2 if kind==2 else 0
        (d/'config.mem').write_text(''.join(f'{v:08x}\n' for v in cfg))
        tests.sparse_mem(d/'init.mem',initial);tests.sparse_mem(d/'golden.mem',golden)
        (d/'required.mem').write_text('@00000000\n0\n');tasks.append(d)
    binary=tests.build(out,16,verilator,1)
    result=tests.run_suite(binary,out,'gemm_bus_errors',tasks)
    if not result['passed']:raise RuntimeError((out/'gemm_bus_errors.log').read_text()[-6000:])
    if ([row.get('task') for row in result['measurements']]!=list(range(5)) or
            [row.get('error') for row in result['measurements']]!=[0,3,0,3,0]):
        raise RuntimeError('GEMM错误和恢复任务结果不完整')
    log=(out/'gemm_bus_errors.log').read_text()
    cross=re.findall(r'PAGE_GUARD_CROSS task=0 lhs_before=(\d+) lhs_after=(\d+) rhs_before=(\d+) rhs_after=(\d+) output_before=(\d+) output_after=(\d+)',log)
    writes=re.findall(r'PAGE_GUARD_WRITE_ERROR task=3 aw=(\d+) bytes=(\d+)',log)
    if len(cross)!=1 or any(int(value)<1 for value in cross[0]) or writes!=[('1','4')]:
        raise RuntimeError('GEMM跨页或写错误握手记录不完整')
    return result

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('--out',type=Path,required=True)
    parser.add_argument('--verilator',default='verilator')
    parser.add_argument('--guard-only',action='store_true')
    args=parser.parse_args()
    try:base=PATHS['resolve_build_directory'](args.out)
    except ValueError as error:parser.error(str(error))
    executable=shutil.which(args.verilator)
    if not executable:parser.error(f'Verilator not found: {args.verilator}')
    args.verilator=str(Path(executable).resolve())
    try:base.mkdir(parents=True,exist_ok=False);out=base
    except FileExistsError:
        if not base.is_dir():parser.error(f'Output is not a directory: {base}')
        out=PATHS['resolve_build_directory'](tempfile.mkdtemp(prefix='run-',dir=base))
    PATHS['tool_environment'](out);print('OUTPUT_DIRECTORY',out,flush=True)
    result={'page_guard':page_guard(out/'page_guard',args.verilator)}
    if not args.guard_only:result['gemm_errors']=npu_errors(out/'npu_errors',args.verilator)
    result['passed']=True
    (out/'summary.json').write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps(result,indent=2))

if __name__=='__main__':main()
