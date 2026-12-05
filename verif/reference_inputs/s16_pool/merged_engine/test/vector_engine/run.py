#!/usr/bin/env python3
"""Test the Vector Compute Engine and DMA using independent integer references."""
from pathlib import Path
import argparse,hashlib,json,re,shlex,subprocess,sys
from prepare_add_replay import prepare_replay
from compare_reference import prepare_reference
ROOT=Path(__file__).resolve().parents[5]
HERE=Path(__file__).resolve().parent

def command(args,log):
    with log.open('w') as f:
        f.write('$ '+' '.join(map(str,args))+'\n');f.flush()
        result=subprocess.run(list(map(str,args)),cwd=ROOT,stdout=f,stderr=subprocess.STDOUT)
    if result.returncode:
        print(log.read_text()[-16000:]);raise RuntimeError(f'Command failed: {log}')

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--source-root',type=Path,default=ROOT,help='包含候选 RTL 的独立源码目录')
    p.add_argument('--reference-engine',type=Path,help='使用同一公开输入逐周期比较的参考 vector_engine 源文件')
    p.add_argument('--verilator',default='verilator');p.add_argument('--out',type=Path,default=ROOT/'build/vector_engine')
    p.add_argument('--lint-only',action='store_true',help='检查实验接口的语法和层次连接')
    p.add_argument('--s16-only',action='store_true',help='执行单个完整十六位深度卷积测试')
    p.add_argument('--pes',type=int,nargs='+',help='parallel PE counts; default min(8, tile)');p.add_argument('--tile',type=int,default=16)
    p.add_argument('--jobs',type=int,default=1);p.add_argument('--perf',action='store_true');p.add_argument('--skip-build',action='store_true')
    p.add_argument('--window-study',action='store_true',help='aligned DW shapes with the common two-cycle read service')
    p.add_argument('--cache-sets',type=int,default=128)
    p.add_argument('--cache-line-bytes',type=int,choices=(16,32,64,128),default=16)
    p.add_argument('--bus-width',type=int,choices=(32,64),default=32)
    p.add_argument('--window-lanes',type=int,choices=(4,8,16),help='window response element count; default follows bus bytes')
    p.add_argument('--shared-quant',action='store_true',help='connect the production matrix quantization pipeline')
    p.add_argument('--shared-storage',action='store_true',help='store DW weights and completed INT32 rows in the production shared RAM')
    p.add_argument('--shared-bank-bytes',type=int,choices=(2048,4096,8192),default=4096,help='共享存储每个银行的字节数')
    p.add_argument('--shared-bank-count',type=int,choices=range(6,10),default=8,help='共享存储的物理银行数量')
    p.add_argument('--shared-ia-banks',type=int,choices=range(1,5),default=1,help='向量任务分配给输入数据的银行数量')
    p.add_argument('--check-weight-prefetch',action='store_true',help='检查共享权重预取的地址、数据和任务切换')
    p.add_argument('--check-weight-write-stage',action='store_true',help='检查共享权重写入的单周期寄存、末拍与错误取消')
    p.add_argument('--rtl-assertions',action='store_true',help='启用 RTL 内部的控制和数据有效性断言')
    p.add_argument('--stable-stimulus',action='store_true',help='使用独立随机数生成器确定数据与尺寸，使其不受总线等待周期影响')
    p.add_argument('--xilinx',action='store_true',help='simulate the official Xilinx primitive models')
    p.add_argument('--prepared',type=Path,help='prepared model directory containing nearest-even Add tensors')
    p.add_argument('--softmax-replay',type=Path,help='Softmax tables and original model tensors')
    a=p.parse_args();a.pes=a.pes or [min(8,a.tile)];a.window_lanes=a.window_lanes or a.bus_width//8
    if a.check_weight_write_stage:a.check_weight_prefetch=True
    if a.shared_storage and a.tile!=16:p.error('--shared-storage requires --tile 16')
    if a.shared_storage and a.shared_ia_banks+5>a.shared_bank_count:p.error('共享存储需同时容纳输入、权重和四个部分和银行')
    if a.check_weight_prefetch and not a.shared_storage:p.error('--check-weight-prefetch requires --shared-storage')
    out=a.out.resolve();out.mkdir(parents=True,exist_ok=True)
    csrc=[HERE/'reference.c',HERE/'reference_add.c']
    source_root=a.source_root.resolve()
    conv=source_root/'rtl/npu/conv'
    svsrc=[conv/'conv_im2col_pkg.sv',conv/'vector_engine_pkg.sv']
    svsrc += [x for x in sorted(conv.rglob('*.sv')) if x not in svsrc]
    svsrc += list(sorted((source_root/'rtl/npu/dma').rglob('*.sv')))
    svsrc += [source_root/'rtl/npu/writeback/requant'/name for name in
              ('vec_requant.sv','requant_compute_lane.sv','requant_group_buffer.sv')]
    svsrc += [HERE/'shared_quant_model.sv']
    svsrc += [source_root/'rtl/npu/buffers'/name for name in ('ia_ps_shared_ram.sv','vector_shared_store.sv')]
    svsrc += [source_root/'rtl/common/memory/pseudo_dual_port_ram.v',source_root/'rtl/common/memory/regfile.v',HERE/'vector_engine_dma_top.sv']
    import runpy
    observer_root=source_root/'test/monitors'
    if not observer_root.is_dir():observer_root=ROOT/'test/monitors'
    svsrc = runpy.run_path(str(ROOT / "test/monitors/sources.py"))["with_observers"](
        svsrc, source_root=source_root, observer_root=observer_root)
    if a.check_weight_prefetch:
        observer=source_root/'test/vector_weight_prefetch/observer.sv'
        svsrc.append(observer if observer.exists() else ROOT/'test/vector_weight_prefetch/observer.sv')
    comparison = None
    if a.reference_engine:
        comparison_sources, comparison = prepare_reference(
            a.reference_engine, source_root/'rtl/npu/conv/vector/vector_engine.sv', out)
        svsrc += comparison_sources
    primitive_options=[]
    primitive_sha256=None
    if a.xilinx:
        import pyosys
        library=Path(pyosys.__file__).parent/'share/xilinx/cells_sim.v'
        library_text=library.read_text()
        primitive_names=('LUT1','LUT6','LUT6_2','MUXF7','MUXF8','DSP48E1','FDRE')
        models=[]
        for name in primitive_names:
            match=re.search(r'^module '+name+r'\b.*?^endmodule',library_text,re.MULTILINE|re.DOTALL)
            if match is None:raise RuntimeError(f'Missing official primitive model: {name}')
            models.append(match.group(0))
        model_file=out/'xilinx_primitives.sv';model_file.write_text('\n\n'.join(models)+'\n')
        primitive_options=['-DXILINX_FPGA',model_file]
        primitive_sha256=hashlib.sha256(library.read_bytes()).hexdigest()
    cflags=['-std=c11','-O2','-Wall','-Wextra','-Werror']
    result={'verification':'RTL engine + production DMA; independent signed-integer nearest-even reference','tile':a.tile,'cache_sets':a.cache_sets,
            'cache_line_bytes':a.cache_line_bytes,'cache_bytes':2*a.cache_sets*a.cache_line_bytes,
            'bus_width':a.bus_width,'window_lanes':a.window_lanes,'shared_quant':a.shared_quant,'shared_storage':a.shared_storage,
            'shared_bank_bytes':a.shared_bank_bytes,'shared_bank_count':a.shared_bank_count,'shared_ia_banks':a.shared_ia_banks,
            'check_weight_prefetch':a.check_weight_prefetch,
            'check_weight_write_stage':a.check_weight_write_stage,
            'rtl_assertions':a.rtl_assertions,
            'stable_stimulus':a.stable_stimulus,
            'implementation':'official Xilinx primitive models' if a.xilinx else 'generic',
            'primitive_library_sha256':primitive_sha256,
            'verilator':subprocess.check_output([a.verilator,'--version'],text=True).strip(),'runs':[]}
    if comparison is not None: result['cycle_comparison'] = comparison
    if a.window_study:
        result['workload_suite']='aligned depthwise windows'
        result['memory_service']={'bus_bits':a.bus_width,'first_read_response_after_ar_cycles':3,
                                  'read_beat_interval_cycles':2,'between_read_bursts_cycles':3,
                                  'random_wait':False}
    replay=out/'add_replay.bin'
    if a.prepared: result['replay']=prepare_replay(a.prepared,replay)
    for pe in a.pes:
        folder=out/f'pe{pe}';folder.mkdir(exist_ok=True);objects=[]
        source_reader=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))
        rtl_inputs=source_reader['input_files'](svsrc,source_root)
        sources=set(csrc+rtl_inputs+[HERE/'main.cpp',HERE/'prepare_add_replay.py',HERE/'compare_reference.py',Path(__file__)]+list(HERE.glob('*.h')))
        if a.s16_only:sources.add(HERE/'s16_nmsis_var_cases.txt')
        for src in csrc:
            deps=subprocess.check_output(list(map(str,['gcc',*cflags,'-MM','-MT','deps',src])),cwd=ROOT,text=True)
            sources.update((ROOT/x).resolve() for x in shlex.split(deps.replace('\\\n',' ').split(':',1)[1]))
        source_sha={str(f):hashlib.sha256(f.read_bytes()).hexdigest() for f in sources}
        manifest=folder/'build.json'
        identity={'sha256':source_sha,'pe':pe,'tile':a.tile,'cache_sets':a.cache_sets,'cache_line_bytes':a.cache_line_bytes,
                  'bus_width':a.bus_width,'window_lanes':a.window_lanes,'shared_quant':a.shared_quant,'shared_storage':a.shared_storage,
                  'shared_bank_bytes':a.shared_bank_bytes,'shared_bank_count':a.shared_bank_count,'shared_ia_banks':a.shared_ia_banks,
                  'check_weight_prefetch':a.check_weight_prefetch,
                  'check_weight_write_stage':a.check_weight_write_stage,
                  'rtl_assertions':a.rtl_assertions,
                  's16_only':a.s16_only,
                  'xilinx':a.xilinx,'primitive_library_sha256':primitive_sha256}
        if a.lint_only:
            command([a.verilator,'-O0','--lint-only','--assert','--timing','--top-module','vector_engine_dma_top',
                     '-Wno-fatal','-Wno-PINMISSING','-DNPU_S16_EXPERIMENT=1',f'-GTILE={a.tile}',f'-GPE_COUNT={pe}',
                     f'-GCACHE_SETS={a.cache_sets}',f'-GCACHE_LINE_BYTES={a.cache_line_bytes}',f'-GBUS_WIDTH={a.bus_width}',
                     f'-GWINDOW_LANES={a.window_lanes}',f'-GSHARED_STORAGE_ENABLE={int(a.shared_storage)}',
                     f'-GSHARED_BANK_BYTES={a.shared_bank_bytes}',f'-GSHARED_BANK_COUNT={a.shared_bank_count}',
                     f'-GSHARED_IA_BANKS={a.shared_ia_banks}',f'-I{source_root}/include',ROOT/'test/conv_npu/simulator.vlt',
                     *svsrc,*primitive_options],folder/'lint.log')
            print(f'Experiment hierarchy lint passed: {folder / "lint.log"}')
            return 0
        if not a.skip_build:
            for i,src in enumerate(csrc):
                obj=folder/f'c{i}.o';objects.append(obj)
                command(['gcc',*cflags,'-c',src,'-o',obj],folder/f'c{i}.log')
            lib=folder/'libreference.a';command(['ar','rcs',lib,*objects],folder/'ar.log')
            command([a.verilator,'--cc','--exe','--assert','--top-module','vector_engine_dma_top','-Wno-fatal',
                     '-Wno-PINMISSING',f'-GTILE={a.tile}',f'-GPE_COUNT={pe}',f'-GCACHE_SETS={a.cache_sets}',
                     f'-GCACHE_LINE_BYTES={a.cache_line_bytes}',f'-GBUS_WIDTH={a.bus_width}',f'-GWINDOW_LANES={a.window_lanes}',
                     f'-GSHARED_QUANT_ENABLE={int(a.shared_quant)}',f'-GSHARED_STORAGE_ENABLE={int(a.shared_storage)}',
                     f'-GSHARED_BANK_BYTES={a.shared_bank_bytes}',f'-GSHARED_BANK_COUNT={a.shared_bank_count}',f'-GSHARED_IA_BANKS={a.shared_ia_banks}',
                     '--Mdir',folder/'obj',
                     '--output-groups','0','--output-split','12000','--output-split-cfuncs','200',
                     '-CFLAGS',f'-std=c++{20 if a.rtl_assertions else 17} --param=ggc-min-expand=5 --param=ggc-min-heapsize=4096 -DTEST_TILE_SIZE={a.tile} -DTEST_BUS_WIDTH={a.bus_width}',
                     '-LDFLAGS',lib,f'-I{source_root}/include',ROOT/'test/conv_npu/simulator.vlt',*svsrc,*primitive_options,
                     *(['-DVECTOR_CHECK_REGISTERED_WRITE=1'] if a.check_weight_write_stage else []),
                     *(['-DNPU_SIM_ASSERT=1','--timing'] if a.rtl_assertions else []),
                     *(['-DNPU_S16_EXPERIMENT=1'] if a.s16_only else []),HERE/'main.cpp'],folder/'verilate.log')
            command(['make','-C',folder/'obj','-f','Vvector_engine_dma_top.mk','-j',a.jobs,
                     'OPT_FAST=-O1','OPT_SLOW=-O0','OPT_GLOBAL=-O1','VK_PCH_I_FAST=',
                     'VK_PCH_I_SLOW=','CFG_CXXFLAGS_PCH=-E'],folder/'build.log')
            if any(hashlib.sha256(Path(n).read_bytes()).hexdigest()!=h for n,h in source_sha.items()):
                raise RuntimeError('Sources changed during compilation; rebuild required')
            manifest.write_text(json.dumps(identity,indent=2)+'\n')
        else:
            old=json.loads(manifest.read_text())
            if old!=identity:raise RuntimeError('Sources or parameters changed; rebuild required')
        if a.s16_only:
            logfile=folder/'s16_first.log'
            command([folder/'obj/Vvector_engine_dma_top','--s16-only','--s16-vectors',HERE/'s16_nmsis_var_cases.txt'],logfile)
            text=logfile.read_text();print(text,flush=True)
            if 'S16_DW_FIRST_PASS' not in text or 'S16_DW_NMSIS_PASS' not in text:raise RuntimeError('缺少十六位深度卷积测试完成记录')
            return 0
        logfile=folder/('perf.log' if a.perf else 'functional.log')
        command([folder/'obj/Vvector_engine_dma_top']+(['--perf'] if a.perf else [])+(['--window-study'] if a.window_study else [])+
                (['--stable-stimulus'] if a.stable_stimulus else [])+
                (['--replay',replay] if a.prepared else [])+
                (['--softmax-replay',a.softmax_replay.resolve()] if a.softmax_replay else []),logfile)
        text=logfile.read_text();print(text,flush=True);assert 'VECTOR_ENGINE_DMA_PASS' in text
        rows=[]
        for line in text.splitlines():
            if line.startswith('CASE '):
                parts=line.split();rows.append({'name':parts[1],**{k:int(v) for k,v in (pair.split('=') for pair in parts[2:])}})
        totals=re.search(r'VECTOR_ENGINE_DMA_PASS cases=(\d+) outputs=(\d+) add_cases=(\d+) add_outputs=(\d+) softmax_cases=(\d+) softmax_outputs=(\d+)',text)
        if not totals: raise RuntimeError('Incomplete verification result')
        result['runs'].append({'pe':pe,'passed':True,'cases':rows,'log':str(logfile),
                              'totals':dict(zip(('cases','outputs','add_cases','add_outputs','softmax_cases','softmax_outputs'),map(int,totals.groups()))),
                              'executable_sha256':hashlib.sha256((folder/'obj/Vvector_engine_dma_top').read_bytes()).hexdigest()})
        if comparison is not None:
            compared = re.search(r'VECTOR_ENGINE_EQUIVALENCE_PASS cycles=(\d+) output_ports=(\d+)', text)
            if compared is None: raise RuntimeError('缺少逐周期对照完成记录')
            result['runs'][-1]['cycle_comparison'] = {
                'cycles': int(compared[1]), 'output_ports': int(compared[2]), 'passed': True}
        (out/('performance.json' if a.perf else 'summary.json')).write_text(json.dumps(result,indent=2)+'\n')
    return 0
if __name__=='__main__':sys.exit(main())
