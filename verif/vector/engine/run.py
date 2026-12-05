#!/usr/bin/env python3
"""Test the Vector Compute Engine and DMA using independent integer references."""
from pathlib import Path
import argparse,hashlib,json,os,re,shlex,shutil,subprocess,sys,tempfile
sys.dont_write_bytecode=True
from prepare_add_replay import prepare_replay
from compare_reference import prepare_reference
ROOT=Path(__file__).resolve().parents[3]
HERE=Path(__file__).resolve().parent
sys.path.insert(0,str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory,tool_environment

def command(args,log):
    log=resolve_build_directory(log)
    log.parent.mkdir(parents=True,exist_ok=True)
    with log.open('w') as f:
        f.write('$ '+' '.join(map(str,args))+'\n');f.flush()
        result=subprocess.run(list(map(str,args)),cwd=log.parent,env=tool_environment(log.parent),stdout=f,stderr=subprocess.STDOUT)
    if result.returncode:
        print(log.read_text()[-16000:]);raise RuntimeError(f'Command failed: {log}')

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--source-root',type=Path,default=ROOT,help='包含候选 RTL 的独立源码目录')
    p.add_argument('--reference-engine',type=Path,help='使用同一公开输入逐周期比较的参考 vector_engine 源文件')
    p.add_argument('--reference-phase',choices=('posedge','negedge'),default='negedge',
                   help='逐周期输出比较的取样边沿；复位有效时不进行比较')
    p.add_argument('--verilator',default='verilator');p.add_argument('--out',type=Path,default=ROOT/'build/verification/vector/engine')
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
    if len(set(a.pes))!=len(a.pes):p.error('--pes must not contain duplicates')
    if a.reference_phase!='negedge' and not a.reference_engine:p.error('--reference-phase requires --reference-engine')
    if a.check_weight_write_stage:a.check_weight_prefetch=True
    if a.shared_storage and a.tile!=16:p.error('--shared-storage requires --tile 16')
    if a.shared_storage and a.shared_ia_banks+5>a.shared_bank_count:p.error('共享存储需同时容纳输入、权重和四个部分和银行')
    if a.check_weight_prefetch and not a.shared_storage:p.error('--check-weight-prefetch requires --shared-storage')
    try: output_root=resolve_build_directory(a.out)
    except ValueError as error: p.error(str(error))
    executable=shutil.which(a.verilator)
    if executable is None: p.error(f'Verilator executable not found: {a.verilator}')
    a.verilator=str(Path(executable).resolve())
    if a.skip_build:
        manifests=[resolve_build_directory(output_root/f'pe{pe}/build.json') for pe in a.pes]
        if not all(path.is_file() for path in manifests):
            p.error('--skip-build requires --out to name a registered run directory')
    output_root.mkdir(parents=True,exist_ok=True)
    out=resolve_build_directory(tempfile.mkdtemp(prefix='rerun-' if a.skip_build else 'run-',dir=output_root))
    build_root=output_root if a.skip_build else out
    print(f'输出目录：{out}',flush=True)
    csrc=[HERE/'reference.c',HERE/'reference_add.c']
    source_root=a.source_root.resolve()
    conv=source_root/'rtl/npu/conv'
    svsrc=[conv/'conv_im2col_pkg.sv',conv/'vector_engine_pkg.sv']
    svsrc += [x for x in sorted(conv.rglob('*.sv')) if x not in svsrc]
    svsrc += list(sorted((source_root/'rtl/npu/dma').rglob('*.sv')))
    svsrc += [source_root/'rtl/npu/writeback/requant'/name for name in
              ('vec_requant.sv','requant_shared_multiplier.sv','requant_compute_lane.sv','requant_group_buffer.sv')]
    svsrc += [HERE/'shared_quant_model.sv']
    svsrc += [source_root/'rtl/npu/buffers'/name for name in ('ia_ps_shared_ram.sv','vector_shared_store.sv')]
    svsrc += [source_root/'rtl/common/memory/pseudo_dual_port_ram.v',source_root/'rtl/common/memory/regfile.v',HERE/'vector_engine_dma_top.sv']
    import runpy
    observer_root=source_root/'verif/monitors/support'
    if not observer_root.is_dir():observer_root=source_root/'test/monitors'
    if not observer_root.is_dir():observer_root=ROOT/'verif/monitors/support'
    svsrc = runpy.run_path(str(ROOT / "verif/monitors/support/sources.py"))["with_observers"](
        svsrc, source_root=source_root, observer_root=observer_root)
    if a.check_weight_prefetch:
        observer=source_root/'verif/vector/cases/vector_weight_prefetch/observer.sv'
        svsrc.append(observer if observer.exists() else ROOT/'verif/vector/cases/vector_weight_prefetch/observer.sv')
    comparison = None
    if a.reference_engine:
        comparison_sources, comparison = prepare_reference(
            a.reference_engine, source_root/'rtl/npu/conv/vector/vector_engine.sv', out, phase=a.reference_phase)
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
    env=tool_environment(out)
    tools={'verilator':subprocess.check_output([a.verilator,'--version'],cwd=out,env=env,text=True).strip(),
           'cxx':subprocess.check_output([os.environ.get('CXX','g++'),'--version'],cwd=out,env=env,text=True).strip()}
    result={'verification':'RTL engine + production DMA; independent signed-integer nearest-even reference',
            'output_directory':str(out),'build_directory':str(build_root),'tile':a.tile,'cache_sets':a.cache_sets,
            'cache_line_bytes':a.cache_line_bytes,'cache_bytes':2*a.cache_sets*a.cache_line_bytes,
            'bus_width':a.bus_width,'window_lanes':a.window_lanes,'shared_quant':a.shared_quant,'shared_storage':a.shared_storage,
            'shared_bank_bytes':a.shared_bank_bytes,'shared_bank_count':a.shared_bank_count,'shared_ia_banks':a.shared_ia_banks,
            'check_weight_prefetch':a.check_weight_prefetch,
            'check_weight_write_stage':a.check_weight_write_stage,
            'rtl_assertions':a.rtl_assertions,
            'reference_phase':a.reference_phase if a.reference_engine else None,
            'stable_stimulus':a.stable_stimulus,
            'implementation':'official Xilinx primitive models' if a.xilinx else 'generic',
            'primitive_library_sha256':primitive_sha256,
            'verilator':tools['verilator'],'runs':[]}
    runtime_inputs={}
    for data in (a.prepared,a.softmax_replay):
        if data:
            path=data.resolve()
            for entry in ([path] if path.is_file() else sorted(p for p in path.rglob('*') if p.is_file())):
                runtime_inputs[str(entry)]=hashlib.sha256(entry.read_bytes()).hexdigest()
    result['runtime_inputs_sha256']=runtime_inputs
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
        build_folder=resolve_build_directory(build_root/f'pe{pe}')
        binary=resolve_build_directory(build_folder/'obj/Vvector_engine_dma_top')
        source_reader=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))
        rtl_inputs=source_reader['input_files'](svsrc,source_root)
        sources=set(csrc+rtl_inputs+[HERE/'main.cpp',HERE/'prepare_add_replay.py',HERE/'compare_reference.py',Path(__file__),ROOT/'verif/conv/npu/simulator.vlt']+list(HERE.glob('*.h')))
        if a.reference_engine:sources.add(a.reference_engine.resolve())
        for src in csrc:
            deps=subprocess.check_output(list(map(str,['gcc',*cflags,'-MM','-MT','deps',src])),cwd=folder,env=tool_environment(folder),text=True)
            sources.update((folder/x).resolve() for x in shlex.split(deps.replace('\\\n',' ').split(':',1)[1]))
        source_hashes={f:hashlib.sha256(f.read_bytes()).hexdigest() for f in sources}
        source_sha={('@generated/'+str(f.relative_to(out)) if f.is_relative_to(out) else str(f)):value
                    for f,value in source_hashes.items()}
        manifest=resolve_build_directory(build_folder/'build.json')
        identity={'sha256':source_sha,'pe':pe,'tile':a.tile,'cache_sets':a.cache_sets,'cache_line_bytes':a.cache_line_bytes,
                  'bus_width':a.bus_width,'window_lanes':a.window_lanes,'shared_quant':a.shared_quant,'shared_storage':a.shared_storage,
                  'shared_bank_bytes':a.shared_bank_bytes,'shared_bank_count':a.shared_bank_count,'shared_ia_banks':a.shared_ia_banks,
                   'check_weight_prefetch':a.check_weight_prefetch,
                   'check_weight_write_stage':a.check_weight_write_stage,
                   'rtl_assertions':a.rtl_assertions,
                   'reference_phase':a.reference_phase if a.reference_engine else None,
                   'xilinx':a.xilinx,'primitive_library_sha256':primitive_sha256,
                  'tools':tools,'build_commands':{'verilator':['--cc','--exe','--assert','--top-module','vector_engine_dma_top',
                    '--output-groups','0','--output-split','12000','--output-split-cfuncs','200'],
                    'cflags':cflags,'make':['OPT_FAST=-O1','OPT_SLOW=-O0','OPT_GLOBAL=-O1']}}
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
                     '-LDFLAGS',lib,f'-I{source_root}/include',ROOT/'verif/conv/npu/simulator.vlt',*svsrc,*primitive_options,
                     *(['-DVECTOR_CHECK_REGISTERED_WRITE=1'] if a.check_weight_write_stage else []),
                     *(['-DNPU_SIM_ASSERT=1','--timing'] if a.rtl_assertions else []),HERE/'main.cpp'],folder/'verilate.log')
            command(['make','-C',folder/'obj','-f','Vvector_engine_dma_top.mk','-j',a.jobs,
                     'OPT_FAST=-O1','OPT_SLOW=-O0','OPT_GLOBAL=-O1','VK_PCH_I_FAST=',
                     'VK_PCH_I_SLOW=','CFG_CXXFLAGS_PCH=-E'],folder/'build.log')
            if any(hashlib.sha256(path.read_bytes()).hexdigest()!=value for path,value in source_hashes.items()):
                raise RuntimeError('Sources changed during compilation; rebuild required')
            manifest.write_text(json.dumps({**identity,'executable':str(binary),
                                'executable_sha256':hashlib.sha256(binary.read_bytes()).hexdigest()},indent=2)+'\n')
        else:
            old=json.loads(manifest.read_text())
            if any(old.get(key)!=value for key,value in identity.items()):
                raise RuntimeError('Sources or parameters changed; rebuild required')
            if (old.get('executable')!=str(binary) or not binary.is_file() or not old.get('executable_sha256') or
                    hashlib.sha256(binary.read_bytes()).hexdigest()!=old['executable_sha256']):
                raise RuntimeError('Executable differs from the registered build')
        logfile=folder/('perf.log' if a.perf else 'functional.log')
        command([binary]+(['--perf'] if a.perf else [])+(['--window-study'] if a.window_study else [])+
                (['--stable-stimulus'] if a.stable_stimulus else [])+
                (['--replay',replay] if a.prepared else [])+
                (['--softmax-replay',a.softmax_replay.resolve()] if a.softmax_replay else []),logfile)
        text=logfile.read_text();print(text,flush=True)
        rows=[]
        for line in text.splitlines():
            if line.startswith('CASE '):
                parts=line.split();rows.append({'name':parts[1],**{k:int(v) for k,v in (pair.split('=') for pair in parts[2:])}})
        totals=re.search(r'VECTOR_ENGINE_DMA_PASS cases=(\d+) outputs=(\d+) add_cases=(\d+) add_outputs=(\d+) softmax_cases=(\d+) softmax_outputs=(\d+)',text)
        if not totals or int(totals[1]) <= 0 or int(totals[2]) <= 0:
            raise RuntimeError('Incomplete verification result')
        result['runs'].append({'pe':pe,'passed':True,'cases':rows,'log':str(logfile),'executable':str(binary),
                              'totals':dict(zip(('cases','outputs','add_cases','add_outputs','softmax_cases','softmax_outputs'),map(int,totals.groups()))),
                              'executable_sha256':hashlib.sha256(binary.read_bytes()).hexdigest()})
        if comparison is not None:
            compared = re.search(r'VECTOR_ENGINE_EQUIVALENCE_PASS cycles=(\d+) output_ports=(\d+)', text)
            if compared is None: raise RuntimeError('缺少逐周期对照完成记录')
            result['runs'][-1]['cycle_comparison'] = {
                'cycles': int(compared[1]), 'output_ports': int(compared[2]), 'passed': True}
        (out/('performance.json' if a.perf else 'summary.json')).write_text(json.dumps(result,indent=2)+'\n')
    return 0
if __name__=='__main__':sys.exit(main())
