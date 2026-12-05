#!/usr/bin/env python3
"""Run an actual external simulator or fail explicitly; never substitute a model."""
import argparse,hashlib,json,shutil,subprocess,sys
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
REPO_ROOT=ROOT.parents[2]
sys.dont_write_bytecode = True
sys.path.insert(0,str(REPO_ROOT/'veri/sim'))
sys.path.insert(0,str(ROOT/'tools'))
from build_paths import resolve_build_directory, tool_environment
from diagnostics import review_profile_warnings
OUTPUT=REPO_ROOT/'build/verification/conv/frontend'
sys.path.insert(0,str(REPO_ROOT))
from scripts.capacity.config import selected_config
FILES=['rtl/conv_im2col_pkg.sv','rtl/conv_sdp_ram.sv','rtl/conv_next_use_predictor.sv',
       'rtl/conv_axi_span_reader.sv','rtl/conv_read_cache.sv','rtl/conv_im2col_frontend.sv',
       'rtl/conv_ia_write_adapter.sv','rtl/conv_ia_tile_path.sv','tests/tb_conv_im2col_frontend.sv']

RTL=REPO_ROOT/'rtl/npu/conv'
FILES=[str((RTL.parent/'dma/cache'/Path(name).name if Path(name).name in {'conv_read_cache.sv', 'conv_sdp_ram.sv', 'conv_next_use_predictor.sv'} else RTL/'axi_read'/Path(name).name if Path(name).name == 'conv_axi_span_reader.sv' else RTL/'im2col'/Path(name).name if Path(name).name == 'conv_im2col_frontend.sv' else RTL/'tile_path'/Path(name).name if Path(name).name in {'conv_ia_write_adapter.sv', 'conv_ia_tile_path.sv'} else RTL/Path(name).name)) if name.startswith('rtl/') else name for name in FILES]

import runpy
FILES = [str((ROOT / name).resolve()) if not Path(name).is_absolute() else name for name in FILES]
FILES = [str(p) for p in runpy.run_path(str(REPO_ROOT / "verif/monitors/support/sources.py"))["with_observers"](FILES)]

def main():
    ap=argparse.ArgumentParser()
    ap.add_argument('--verilator',help='Explicit Verilator executable')
    ap.add_argument('--bus-width',type=int,choices=[32,64],default=32)
    ap.add_argument('--size',type=int,default=16)
    ap.add_argument('--lanes',type=int,default=2)
    ap.add_argument('--narrow-mode',type=int,choices=[0,1,2],default=0,
                    help='0: full width; 1: bus-byte width; 2: alternate by descriptor')
    ap.add_argument('--prefetch',action='store_true')
    ap.add_argument('--windowed',action='store_true')
    ap.add_argument('--cache-sets',type=int)
    ap.add_argument('--cache-bytes',type=int,help='Input cache capacity in bytes; defaults to IM2COL_CACHE_BYTES')
    ap.add_argument('--cache-ways',type=int,default=2)
    ap.add_argument('--line-bytes',type=int,default=16)
    ap.add_argument('--tile-path',action='store_true')
    ap.add_argument('--native-sched-r',type=lambda value:int(value,0),default=0)
    ap.add_argument('--native-sched-groups',type=lambda value:int(value,0),default=0)
    ap.add_argument('--expect-geometry-predictions',type=int,default=-1)
    ap.add_argument('--max-cycles',type=int,default=100000000)
    ap.add_argument('--vectors',type=Path,help='Use an existing vector file')
    ap.add_argument('--out',type=Path,help='Directory for logs, status and compiled RTL')
    a=ap.parse_args()
    if a.cache_sets is not None and a.cache_bytes is not None:
        ap.error('--cache-sets and --cache-bytes are mutually exclusive')
    if a.cache_bytes is not None and (a.cache_bytes<512 or a.cache_bytes>65536 or a.cache_bytes&(a.cache_bytes-1)):
        ap.error('--cache-bytes must be a power of two in 512..65536')
    if a.cache_ways not in (1,2) or a.line_bytes<8 or a.line_bytes>256 or a.line_bytes&(a.line_bytes-1):
        ap.error('Cache geometry requires 1/2 ways and a power-of-two line size in 8..256')
    if a.cache_sets is None:
        capacity=selected_config()['IM2COL_CACHE_BYTES'] if a.cache_bytes is None else a.cache_bytes
        if capacity%(a.cache_ways*a.line_bytes):
            ap.error('Cache bytes must be divisible by ways times line bytes')
        a.cache_sets=capacity//(a.cache_ways*a.line_bytes)
    if a.cache_sets<2 or a.cache_sets&(a.cache_sets-1):
        ap.error('--cache-sets must be a power of two >=2')
    if not 0<=a.native_sched_r<2**32 or not 0<=a.native_sched_groups<2**32:
        ap.error('Native scheduler parameters must be unsigned 32-bit integers')
    if a.expect_geometry_predictions < -1 or not 1<=a.max_cycles<2**32:
        ap.error('Invalid expected prediction count or cycle limit')
    if a.tile_path and a.bus_width!=32:
        ap.error('The standalone tile-path bench uses a 32-bit memory interface')
    if a.tile_path and a.narrow_mode:
        ap.error('Narrow output checks require the direct frontend interface')
    if a.tile_path and (a.native_sched_r or a.native_sched_groups or a.expect_geometry_predictions>=0):
        ap.error('Native scheduler checks require the direct frontend interface')
    try:
        output=resolve_build_directory(a.out or OUTPUT)
    except ValueError as error:
        ap.error(str(error))
    name=f'rtl_s{a.size}_sets{a.cache_sets}_ways{a.cache_ways}_line{a.line_bytes}'
    if a.tile_path: name+='_path'
    name+=f'_bus{a.bus_width}_lanes{a.lanes}_pf{int(a.prefetch)}_win{int(a.windowed)}'
    if a.narrow_mode: name+=f'_narrow{a.narrow_mode}'
    if a.native_sched_r or a.native_sched_groups or a.expect_geometry_predictions>=0:
        name+=f'_native_r{a.native_sched_r}_groups{a.native_sched_groups}'
    output.mkdir(parents=True, exist_ok=True)
    env=tool_environment(output)
    status={'scope':'frontend and optional standalone tile adapter RTL; original npu_top not integrated',
            'size':a.size,'cache_sets':a.cache_sets,'cache_ways':a.cache_ways,
            'line_bytes':a.line_bytes,'cache_data_bytes':a.cache_sets*a.cache_ways*a.line_bytes,'tile_path':a.tile_path,
            'bus_width':a.bus_width,'lanes':a.lanes,'prefetch':a.prefetch,'windowed':a.windowed,
            'narrow_mode':a.narrow_mode,
            'native_sched_r':a.native_sched_r,'native_sched_groups':a.native_sched_groups,
            'expected_geometry_predictions':a.expect_geometry_predictions,'max_cycles':a.max_cycles}
    verilator=shutil.which(a.verilator) if a.verilator else shutil.which('verilator')
    vcs=None if a.verilator else shutil.which('vcs')
    if verilator:verilator=str(Path(verilator).resolve())
    if vcs:vcs=str(Path(vcs).resolve())
    if not(verilator or vcs):
        status.update(status='NOT_RUN',reason=(f'Verilator not found: {a.verilator}' if a.verilator
                                              else 'Neither Verilator nor VCS is installed'))
        (output/'rtl_status.json').write_text(json.dumps(status,indent=2))
        print(json.dumps(status,indent=2));return 2
    vector_path=a.vectors.resolve() if a.vectors else output/f'{name}_vectors.txt'
    if a.vectors:
        if not vector_path.is_file(): ap.error('Vector file does not exist: '+str(vector_path))
    else:
        subprocess.run([sys.executable,str(ROOT/'tests/gen_rtl_vectors.py'),'--size',str(a.size),'--out',str(vector_path)],cwd=output,env=env,check=True)
    status.update(vector_file=str(vector_path),vector_sha256=hashlib.sha256(vector_path.read_bytes()).hexdigest())
    build=output/'objects'/name;build.mkdir(parents=True,exist_ok=True)
    log=output/f'{name}.log'
    try:
        manifest=ROOT/'tests/reviewed_frontend_profiles.json'
        dependency_api=runpy.run_path(str(REPO_ROOT/'scripts/rtl/source_files.py'))
        tracked=dependency_api['input_files']([Path(path) for path in FILES],REPO_ROOT,
                                               include_dirs=[REPO_ROOT/'include'])
        tracked += [Path(__file__).resolve(), ROOT/'tools/diagnostics.py',
                    REPO_ROOT/'scripts/rtl/source_files.py',REPO_ROOT/'verif/monitors/support/sources.py']
        tracked=list(dict.fromkeys(path.resolve() for path in tracked))
        if any(not path.is_relative_to(REPO_ROOT) for path in tracked):
            raise RuntimeError('诊断审核源码必须位于工程目录内')
        configuration_hashes={str(path.relative_to(REPO_ROOT)):hashlib.sha256(path.read_bytes()).hexdigest()
                              for path in tracked}
        manifest_sha256=hashlib.sha256(manifest.read_bytes()).hexdigest()
        additional_manifest=manifest.with_name(manifest.stem+'_additional.json')
        additional_sha256=(hashlib.sha256(additional_manifest.read_bytes()).hexdigest()
                           if additional_manifest.is_file() else None)
        migration_manifest=manifest.with_name('reviewed_frontend_migration.json')
        migration_sha256=(hashlib.sha256(migration_manifest.read_bytes()).hexdigest()
                          if migration_manifest.is_file() else None)
        selected_simulator=verilator or vcs
        simulator_sha256=hashlib.sha256(Path(selected_simulator).read_bytes()).hexdigest()
        def diagnostic_scope(command):
            options=[];skip=False
            for item in command[1:]:
                if skip:skip=False;continue
                if item in ('--Mdir','-o'):skip=True;continue
                if item in FILES:continue
                options.append(item.replace(str(REPO_ROOT),'<REPO_ROOT>'))
            return {'top':'tb_conv_im2col_frontend',
                    'simulator_kind':'verilator' if verilator else 'vcs',
                    'simulator_sha256':simulator_sha256,'options':options,
                    'parameters':{'SIZE':a.size,'SLOT_W':3,'LANES':a.lanes,
                        'FRONTEND_LANES':2 if a.tile_path else a.lanes,'BUS_WIDTH':a.bus_width,
                        'CACHE_SETS':a.cache_sets,'CACHE_WAYS':a.cache_ways,'LINE_BYTES':a.line_bytes,
                        'USE_TILE_PATH':int(a.tile_path),'PREFETCH':int(a.prefetch),'WINDOWED':int(a.windowed),
                        'NARROW_MODE':a.narrow_mode,'NATIVE_SCHED_R':a.native_sched_r,
                        'NATIVE_SCHED_GROUPS':a.native_sched_groups,
                        'EXPECT_GEOMETRY_PREDICTIONS':a.expect_geometry_predictions,'MAX_CYCLES':a.max_cycles,
                        'REGISTER_CACHE_REQUEST':1,'REGISTER_DESCRIPTOR':0,'REGISTER_ROW_ADDRESS':0,
                        'CACHE_RESPONSE_DEPTH':1},
                    'testbench_sha256':hashlib.sha256((ROOT/'tests/tb_conv_im2col_frontend.sv').read_bytes()).hexdigest(),
                    'configuration_sha256':configuration_hashes}
        with log.open('w') as f:
            if verilator:
                cmd=[verilator,'--binary','--timing','--assert','-Wall','-Wno-fatal',f'-I{REPO_ROOT/"include"}',
                     '-DCONV_ASSERT','-DNPU_SIM_ASSERT','--top-module','tb_conv_im2col_frontend',f'-GSIZE={a.size}',f'-GCACHE_SETS={a.cache_sets}',
                     f'-GCACHE_WAYS={a.cache_ways}',f'-GLINE_BYTES={a.line_bytes}',
                     f'-GUSE_TILE_PATH={int(a.tile_path)}',f'-GLANES={a.lanes}',f'-GBUS_WIDTH={a.bus_width}',f'-GNARROW_MODE={a.narrow_mode}',
                     f'-GPREFETCH={int(a.prefetch)}',f'-GWINDOWED={int(a.windowed)}',
                     f'-GNATIVE_SCHED_R={a.native_sched_r}',f'-GNATIVE_SCHED_GROUPS={a.native_sched_groups}',
                     f'-GEXPECT_GEOMETRY_PREDICTIONS={a.expect_geometry_predictions}',f'-GMAX_CYCLES={a.max_cycles}',
                     '--Mdir',str(build),'-j','1']+FILES
                scope=diagnostic_scope(cmd);status['diagnostic_scope']=scope
                subprocess.run(cmd,cwd=build,env=env,stdout=f,stderr=subprocess.STDOUT,check=True)
                binary=build/'Vtb_conv_im2col_frontend'
            else:
                binary=build/'simv'
                cmd=[vcs,'-full64','-sverilog','-timescale=1ns/1ps','+define+CONV_ASSERT',f'+incdir+{REPO_ROOT/"include"}',
                     '-top','tb_conv_im2col_frontend',
                     f'-pvalue+tb_conv_im2col_frontend.SIZE={a.size}',
                     f'-pvalue+tb_conv_im2col_frontend.CACHE_SETS={a.cache_sets}',
                     f'-pvalue+tb_conv_im2col_frontend.CACHE_WAYS={a.cache_ways}',
                     f'-pvalue+tb_conv_im2col_frontend.LINE_BYTES={a.line_bytes}',
                     f'-pvalue+tb_conv_im2col_frontend.USE_TILE_PATH={int(a.tile_path)}',
                     f'-pvalue+tb_conv_im2col_frontend.LANES={a.lanes}',
                     f'-pvalue+tb_conv_im2col_frontend.BUS_WIDTH={a.bus_width}',
                     f'-pvalue+tb_conv_im2col_frontend.NARROW_MODE={a.narrow_mode}',
                     f'-pvalue+tb_conv_im2col_frontend.PREFETCH={int(a.prefetch)}',
                     f'-pvalue+tb_conv_im2col_frontend.WINDOWED={int(a.windowed)}',
                     f'-pvalue+tb_conv_im2col_frontend.NATIVE_SCHED_R={a.native_sched_r}',
                     f'-pvalue+tb_conv_im2col_frontend.NATIVE_SCHED_GROUPS={a.native_sched_groups}',
                     f'-pvalue+tb_conv_im2col_frontend.EXPECT_GEOMETRY_PREDICTIONS={a.expect_geometry_predictions}',
                     f'-pvalue+tb_conv_im2col_frontend.MAX_CYCLES={a.max_cycles}',
                     '-o',str(binary)]+FILES
                scope=diagnostic_scope(cmd);status['diagnostic_scope']=scope
                subprocess.run(cmd,cwd=build,env=env,stdout=f,stderr=subprocess.STDOUT,check=True)
            subprocess.run([str(binary),f'+VECTORS={vector_path}'],
                           cwd=build,env=env,stdout=f,stderr=subprocess.STDOUT,check=True,timeout=180)
        text=log.read_text()
        if 'RTL_FRONTEND_PASS' not in text:raise RuntimeError('PASS marker absent')
        if a.expect_geometry_predictions>=0 and f'RTL_NATIVE_GEOMETRY_PASS predictions={a.expect_geometry_predictions}' not in text:
            raise RuntimeError('Native geometry prediction check absent')
        warnings=[line for line in text.splitlines()
                  if line.lstrip().startswith(('%Warning','Warning-[','Warning:'))]
        profile,specific_reviews,unexpected=review_profile_warnings(warnings,REPO_ROOT,manifest,scope)
        status.update(warnings=warnings,diagnostic_profile=profile,reviewed_diagnostics=specific_reviews,
                      unreviewed_diagnostics=unexpected,command=cmd)
        if profile is None: raise RuntimeError('no matching diagnostic profile')
        if unexpected: raise RuntimeError('unreviewed lint warnings: '+repr(unexpected))
        if (hashlib.sha256(manifest.read_bytes()).hexdigest()!=manifest_sha256 or
                (hashlib.sha256(additional_manifest.read_bytes()).hexdigest()
                 if additional_manifest.is_file() else None)!=additional_sha256 or
                (hashlib.sha256(migration_manifest.read_bytes()).hexdigest()
                 if migration_manifest.is_file() else None)!=migration_sha256 or
                hashlib.sha256(Path(selected_simulator).read_bytes()).hexdigest()!=simulator_sha256 or
                configuration_hashes!={str(path.relative_to(REPO_ROOT)):hashlib.sha256(path.read_bytes()).hexdigest()
                                       for path in tracked}):
            raise RuntimeError('测试期间审核清单、工具或源码发生变化')
        status.update(status='PASS',simulator=verilator or vcs,log=str(log),
                      warnings=warnings,reviewed_diagnostics=specific_reviews,command=cmd)
        rc=0
    except Exception as e:
        status.update(status='FAIL',reason=str(e),log=str(log));rc=1
    (output/'rtl_status.json').write_text(json.dumps(status,indent=2))
    (output/f'{name}_status.json').write_text(json.dumps(status,indent=2))
    print(json.dumps(status,indent=2));return rc
if __name__=='__main__':sys.exit(main())
