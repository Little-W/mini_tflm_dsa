#!/usr/bin/env python3
"""Run source-local INT16 tests with explicit formal or candidate RTL inputs."""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import shutil
import sys
sys.dont_write_bytecode=True
try:
    from .support import ROOT,HERE,command,digest,hashes,output_directory,record_failures,write_json
except ImportError:
    from support import ROOT,HERE,command,digest,hashes,output_directory,record_failures,write_json
sys.path.insert(0,str(ROOT/'scripts/rtl'))
from source_files import input_files,with_dependencies

CASES={
 'parameter_guard':('s16_parameter_guard_tb',('vector_config_check',),('S16_PARAMETER_GUARD_PASS cases=27',)),
 'config':('s16_config_tb',('vector_config_check',),('PASS S16 and S8 configuration, range and rejection checks',)),
 'capability_guard':('s16_capability_guard_tb',('s16_spatial_qualification',),('S16_CAPABILITY_GUARD_PASS combinations=58',)),
 'dw_backend':('s16_dw_backend_tb',('s16_dw_backend','vector_shared_store'),('PASS S16 backend BW=32 128 snapshots','PASS S16 backend BW=64 128 snapshots')),
 'dw_issue_control':('s16_dw_issue_control_tb',('s16_dw_issue_control','s16_dw_vector_accum_grouped'),('PASS actual DW handshake logic, S8 path, S16 groups and backend stalls',)),
 'ps_ownership':('s16_ps_ownership_tb',('s16_snapshot_store','vector_shared_store'),('S16_PS_OWNERSHIP_PASS channels=9',)),
 'shared_dispatch':('s16_shared_dispatch_tb',('s16_shared_nmsis_param_path',),('S16_SHARED_DISPATCH_PASS channels=9',)),
 'status_timing':('s16_status_timing_tb',('s16_status_qualification','s16_status_capture'),('S16_STATUS_TIMING_PASS range_bus_abort=1 drain=1 same_cycle_ack=1',)),
 'axil_register':('s16_axil_register_tb',('npu_axil_reg_if',),('S16_AXIL_REGISTER_PASS caps=0 status=0x1b read_write_backpressure=1',)),
 'write_abort_grant':('s16_write_abort_grant_tb',('s16_output_dma_bridge',),('S16_ABORT_GRANT_PASS BUS=',)),
 'real_top':('s16_real_top_tb',('npu_axil_top','s16_status_capture'),('S16_REAL_TOP_PASS tasks=2 outputs=16384,-180 bias_page_cross=1 output_page_cross=1 irq_ack=1',)),
 'requant_wait':('requant_group_wait_tracker_tb',('requant_group_wait_tracker',),('REQUANT_GROUP_WAIT_PASS withdrawn=1 hold=1 accept=1 rearm=1 cancel=1',)),
 'engine':('vector_engine_dma_top',('vector_engine','s16_dw_backend','s16_spatial_qualification'),
           ('S16_DW_FIRST_PASS','S16_DW_FAULT_PASS cases=8','S16_DW_NMSIS_PASS cases=270',
            'S16_DW_NMSIS_PASS cases=32 outputs=784','S16_POOL_NMSIS_PASS cases=12'))}
def module_catalog(root):
    result={}
    for path in sorted((root/'rtl').rglob('*')):
        if path.suffix not in ('.sv','.v') or 'GV' in path.parts:continue
        text=re.sub(r'//[^\n]*|/\*.*?\*/',' ',path.read_text(),flags=re.S)
        for name in re.findall(r'\b(?:module|package)\s+(\w+)',text):
            if name in result and result[name]!=path:raise ValueError('Duplicate RTL declaration: '+name)
            result[name]=path
    return result


def observers(sources,root):
    spec=importlib.util.spec_from_file_location('s16_test_observers',ROOT/'verif/monitors/support/sources.py')
    module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
    directory=root/'verif/monitors/support'
    if not directory.is_dir():directory=root/'test/monitors'
    if not directory.is_dir():directory=ROOT/'verif/monitors/support'
    return module.with_observers(sources,source_root=root,observer_root=directory)


def vector_bundle(directory):
    directory=directory.resolve();record=json.loads((directory/'vectors.json').read_text())
    if record.get('passed') is not True or record.get('nmsis_executed') is not False:
        raise ValueError('A complete saved-NMSIS vector bundle is required')
    if record['variable']['pixels']!=270 or record['variable']['channels']!=2271 or record['wide']!={'pixels':32,'channels':784,'source_sha256':digest(directory/'s16_nmsis_var_cases.txt')}:
        raise ValueError('Incomplete variable or wide vector coverage')
    if record['pooling']['cases']!=12:raise ValueError('Incomplete pooling coverage')
    if any(digest(path)!=sha for path,sha in record['outputs'].items()):
        raise ValueError('Generated reference files changed')
    paths=[directory/name for name in ('s16_nmsis_var_cases.txt','s16_nmsis_wide_cases.txt','nmsis_engine_vectors.txt')]
    if any(str(path) not in record['outputs'] for path in paths):raise ValueError('Vector bundle file locations differ')
    return paths+[directory/'vectors.json']


def check_engine_records(text, vectors):
    record=json.loads(vectors[3].read_text())
    expected={
        'S16_DW_FIRST_PASS':[r'S16_DW_FIRST_PASS cycles=\d+ values=200,-150'],
        'S16_DW_FAULT_PASS':[r'S16_DW_FAULT_PASS cases=8 recovery_cycles=\d+'],
        'S16_DW_NMSIS_PASS':[f"S16_DW_NMSIS_PASS cases=270 outputs={record['variable']['channels']}",
                             f"S16_DW_NMSIS_PASS cases=32 outputs={record['wide']['channels']}"],
        'S16_POOL_NMSIS_PASS':['S16_POOL_NMSIS_PASS cases=12'],
        'S16_POOL_ONE_BY_ONE_PASS':['S16_POOL_ONE_BY_ONE_PASS cases=2 outputs=136 channels=17 positions=4'],
    }
    lines=text.splitlines()
    for prefix,patterns in expected.items():
        found=[line for line in lines if line.startswith(prefix)]
        if len(found)!=len(patterns) or any(sum(re.fullmatch(pattern,line) is not None for line in found)!=1 for pattern in patterns):
            raise ValueError('Incomplete or duplicate completion records for '+prefix)
    checks=[line for line in lines if line.startswith('S16_ADDRESS_PREFETCH_CHECK')]
    if len(checks)!=1:
        raise ValueError('Missing or duplicate S16 address checks')
    match=re.fullmatch(r'S16_ADDRESS_PREFETCH_CHECK snapshot_cycles=(\d+) pool_starts=(\d+)',checks[0])
    if match is None or min(map(int,match.groups()))==0:
        raise ValueError('S16 address checks require snapshot and pooling activity')


def check_real_top_records(text):
    expected=CASES['real_top'][2][0]
    found=[line for line in text.splitlines() if line.startswith('S16_REAL_TOP_PASS')]
    if found!=[expected]:raise ValueError('Incomplete or duplicate completion records for real_top')


def review_path(name,production_dma=False):
    return {'engine':HERE/('reviewed_lint_production.json' if production_dma else 'reviewed_lint.json'),
            'real_top':HERE/'reviewed_real_top.json'}.get(name)


def reviewed_lint(root,inputs,flags,args,stage,options,name='engine'):
    """Admit individually reviewed diagnostics for the exact tool invocation."""
    audit=review_path(name,getattr(args,'production_dma',False))
    if audit is None or not audit.is_file():return None
    record=json.loads(audit.read_text())
    identity=hashlib.sha256(json.dumps(hashes(inputs),sort_keys=True,separators=(',',':')).encode()).hexdigest()
    backend=Path(args.verilator).parent/'verilator_bin'
    expected={'source_root':str(root),'input_set_sha256':identity,'flags':flags,
              'frontend_sha256':digest(args.verilator),
              'backend_sha256':digest(backend) if backend.is_file() else None}
    if record.get('configuration')!=expected or record.get('stages',{}).get(stage)!=options:return None
    return {(item['message'],item['instance']) for item in record['diagnostics']}


def run_unit(name,root,catalog,folder,args,*,bus=64,vectors=()):
    top,required,markers=CASES[name]
    if name in ('config','parameter_guard'):
        required=(*required,'s16_spatial_qualification')
    missing=[module for module in required if module not in catalog]
    if missing:raise ValueError('Selected RTL lacks required modules: '+', '.join(missing))
    engine=name=='engine'
    sources=[catalog[module] for module in required]
    if engine:sources.extend((HERE/'engine/vector_engine_dma_top.sv',HERE/'engine/shared_quant_model.sv',
                              ROOT/'verif/reference_inputs/s16_address_prefetch_observer.sv'))
    else:sources.append(HERE/(top+'.sv'))
    if name=='real_top':sources.append(ROOT/'verif/conv/npu/axi_memory.sv')
    sources=observers(with_dependencies(sources,root),root)
    includes=[root/'include',HERE,root/'rtl/npu/ps_compact']
    config=ROOT/'verif/conv/npu/simulator.vlt'
    extra=[Path(__file__),HERE/'support.py',ROOT/'scripts/rtl/source_files.py',ROOT/'verif/monitors/support/sources.py',config,*vectors]
    if engine:extra.extend(path for path in (HERE/'engine').iterdir() if path.is_file())
    inputs=input_files([*sources,*extra],root,includes)
    before=hashes(inputs);write_json(folder/'inputs_before.json',before)
    flags=['--assert','--timescale','1ns/1ps','--top-module',top,*[f'-I{path}' for path in includes]]
    flags+=['-DGEMPACT_PS_COMPRESS=1','-DGEMMORA_PS_POOL_BYTES=49152','-DGEMMORA_PS_FORCE_RAW=1']
    if name=='write_abort_grant':flags.append(f'-GBUS_WIDTH={bus}')
    if engine:
        flags+=['-GTILE=16','-GPE_COUNT=8','-GBUS_WIDTH=64','-GWINDOW_LANES=8','-GSHARED_STORAGE_ENABLE=1',
                 '-GSHARED_BANK_BYTES=8192','-GSHARED_BANK_COUNT=7','-GSHARED_IA_BANKS=1','-GREGISTER_DMA_BUS_ERROR=1']
        if args.production_dma:
            flags+=['-GS16_WINDOW_COALESCE=1','-GCACHE_SETS=16','-GCACHE_LINE_BYTES=128']
    stage='lint' if args.lint_only else 'generation'
    options=['--lint-only','--timing','-sv'] if args.lint_only else (
        ['--cc','--exe','--build','-j',str(args.jobs),'--output-split','10000',
         '--output-split-cfuncs','1000','-std=c++20 -O0 -DTEST_TILE_SIZE=16 -DTEST_BUS_WIDTH=64'] if engine else
        ['--binary','--timing','-sv','--build','-j',str(args.jobs),'--output-split','10000',
         '--output-split-cfuncs','1000','-std=c++20 -O0'])
    reviewed=reviewed_lint(root,inputs,flags,args,stage,options,name)
    audit_path=review_path(name,args.production_dma)
    audit_before=digest(audit_path) if audit_path is not None and audit_path.is_file() else None
    report={'case':name,'mode':args.mode,'source_root':str(root),'passed':False,'run_performed':False}
    try:
        if args.lint_only:
            command([args.verilator,'--lint-only','--timing','-sv',*(['-Wno-fatal'] if reviewed is not None else []),*flags,config,*sources],folder/'lint.log',reviewed=reviewed)
            report['lint_passed']=True
        else:
            link=[]
            if engine:
                objects=[]
                for index,source in enumerate((HERE/'engine/reference.c',HERE/'engine/reference_add.c')):
                    obj=folder/f'reference_{index}.o'
                    command([args.cc,'-std=c11','-O2','-Wall','-Wextra','-Werror','-c',source,'-o',obj],folder/f'c_{index}.log')
                    objects.append(obj)
                library=folder/'libreference.a'
                command([args.ar,'rcs',library,*objects],folder/'archive.log')
                link=['--cc','--exe',HERE/'engine/main.cpp','-LDFLAGS',library,
                      '-CFLAGS','-std=c++20 -O0 -DTEST_TILE_SIZE=16 -DTEST_BUS_WIDTH=64']
            else:link=['--binary','--timing','-sv','-CFLAGS','-std=c++20 -O0']
            command([args.verilator,*link,'--build','-j',args.jobs,'--Mdir',folder/'obj',
                     '--output-split','10000','--output-split-cfuncs','1000',*(['-Wno-fatal'] if reviewed is not None else []),*flags,config,*sources],folder/'build.log',reviewed=reviewed)
            binary=folder/f'obj/V{top}'
            run=[binary]
            if engine:
                run+=['--s16-only','--s16-vectors',vectors[0],'--s16-wide-vectors',vectors[1],'--s16-pool-vectors',vectors[2]]
            if name=='real_top':run+=['+NO_RANDOM_WAIT']
            report['run_performed']=True
            command(run,folder/'run.log',timeout=args.timeout)
            text='\n'.join((folder/'run.log').read_text().splitlines()[1:])
            if engine:check_engine_records(text,vectors)
            elif name=='real_top':check_real_top_records(text)
            elif not all(marker in text for marker in markers):raise ValueError('Incomplete completion records for '+name)
            if name=='write_abort_grant' and f'S16_ABORT_GRANT_PASS BUS={bus}' not in text:
                raise ValueError('Missing bus-width-specific completion record')
            report.update(passed=True,run_performed=True,executable_sha256=digest(binary))
    finally:
        after=hashes(inputs);write_json(folder/'inputs_after.json',after)
        report['inputs_unchanged']=before==after
        report['audit_sha256']=audit_before
        report['audit_unchanged']=audit_before==(digest(audit_path) if audit_path is not None and audit_path.is_file() else None)
        report['passed']=report['passed'] and before==after and report['audit_unchanged']
        write_json(folder/'summary.json',report)
    if before!=after or not report['audit_unchanged']:raise ValueError('Verification inputs changed')
    return report


@record_failures('failure.json','summary.json')
def main(argv=None):
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--mode',choices=('formal','candidate'),default='formal')
    parser.add_argument('--source-root',type=Path)
    parser.add_argument('--case',nargs='+',choices=(*CASES,'linear'),default=['parameter_guard'])
    parser.add_argument('--out',type=Path);parser.add_argument('--vectors',type=Path)
    parser.add_argument('--verilator',default='verilator');parser.add_argument('--cc',default='gcc');parser.add_argument('--ar',default='ar')
    parser.add_argument('--jobs',type=int,default=1);parser.add_argument('--timeout',type=int,default=300)
    parser.add_argument('--lint-only',action='store_true')
    parser.add_argument('--production-dma',action='store_true')
    args=parser.parse_args(argv)
    if len(args.case)!=len(set(args.case)) or args.jobs<1 or args.timeout<1:parser.error('Duplicate cases or invalid process limits')
    if args.production_dma and args.case!=['engine']:parser.error('Production DMA parameters require only the engine case')
    if args.mode=='candidate' and args.source_root is None:parser.error('Candidate mode requires --source-root')
    root=(args.source_root or ROOT).resolve()
    if args.mode=='formal' and root!=ROOT:
        parser.error('Formal mode requires the current repository source root')
    if args.mode=='candidate' and 'linear' in args.case:parser.error('linear uses the formal engine interface')
    if 'linear' in args.case:parser.error('The linear entry requires a separately audited diagnostic policy')
    executable=shutil.which(args.verilator)
    if executable is None:parser.error('Verilator is unavailable')
    args.verilator=str(Path(executable).resolve())
    tools={}
    import subprocess
    for name,value in (('verilator',args.verilator),('cc',args.cc),('ar',args.ar),('cxx','g++'),('make','make')):
        executable=shutil.which(value)
        if executable is None:parser.error(name+' is unavailable')
        path=Path(executable).resolve()
        version=subprocess.run([str(path),'--version'],capture_output=True,text=True,check=True)
        if version.stderr:parser.error(name+' version command emitted diagnostics')
        tools[name]={'path':str(path),'sha256':digest(path),'version':version.stdout.strip()}
    args.cc=tools['cc']['path'];args.ar=tools['ar']['path']
    vectors=vector_bundle(args.vectors) if args.vectors is not None else []
    if 'engine' in args.case and not vectors:parser.error('Engine coverage requires --vectors from generate_vectors.py')
    readonly=[*([root] if root!=ROOT else []),*([args.vectors] if args.vectors else [])]
    out=output_directory(args.out,readonly=readonly)
    write_json(out/'tools.json',tools)
    catalog=module_catalog(root);rows=[]
    for name in args.case:
        if name=='linear':
            script=ROOT/'verif/vector/engine/run.py'
            inputs=[path for directory in (ROOT/'rtl',ROOT/'include',ROOT/'verif/vector/engine',ROOT/'verif/monitors/support')
                    for path in directory.rglob('*') if path.is_file() and path.suffix in ('.sv','.v','.vh','.svh','.h','.c','.cpp','.py')]
            before=hashes(inputs);write_json(out/'linear_inputs_before.json',before)
            command([sys.executable,'-B',script,'--source-root',ROOT,'--out',out/'linear',
                '--verilator',args.verilator,'--jobs',args.jobs,'--tile','16','--pes','8','--bus-width','64',
                '--window-lanes','8','--stable-stimulus'],out/'linear.log',timeout=1800)
            text='\n'.join((out/'linear.log').read_text().splitlines()[1:])
            names=[f'CASE v{op}_s16_{length} ' for op in range(4,9) for length in (1,3,16,17,65)]
            names+=['CASE dot_s16_wrap ','CASE max_negative_s16 ','VECTOR_ENGINE_DMA_PASS']
            after=hashes(inputs);write_json(out/'linear_inputs_after.json',after)
            if not all(marker in text for marker in names) or after!=before:
                raise ValueError('Formal INT16 linear coverage or source checks are incomplete')
            rows.append({'case':'linear','passed':True,'run_performed':True,'int16_cases':27,'full_functional_suite':True})
            continue
        for bus in ((32,64) if name=='write_abort_grant' else (64,)):
            folder=out/(name+(f'_bus{bus}' if name=='write_abort_grant' else ''));folder.mkdir()
            rows.append(run_unit(name,root,catalog,folder,args,bus=bus,vectors=vectors if name=='engine' else ()))
    value={'passed':not args.lint_only and all(row['passed'] for row in rows),'lint_only':args.lint_only,
           'mode':args.mode,'source_root':str(root),'tests':rows,'verilator':args.verilator,'verilator_sha256':digest(args.verilator)}
    write_json(out/'summary.json',value);print(out)
    return 0


if __name__=='__main__':raise SystemExit(main())
