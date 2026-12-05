#!/usr/bin/env python3
"""Aggregate measured Invoke cycles and per-operator profiling records."""
from __future__ import annotations
import argparse
from contextlib import contextmanager
import fcntl
import os
import stat
import struct
import csv
import json
from pathlib import Path
from statistics import mean
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path[:0] = [str(ROOT), str(ROOT / 'verif/tflm/model_benchmark/support')]

from model_data import MODELS, validate_model
from verif.tflm.model_benchmark.run import (HARDWARE_MODE, MODE_NAMES, constants, expected_jobs,
    selection_keys, validate_case, verify_firmware, verify_sources, write_json)
from build_sim import CPU_PROFILES, digest, parse_log
from build_paths import resolve_build_directory


def write_csv(path, rows):
    with path.open('x',newline='') as stream:
        if not rows:
            return
        writer=csv.DictWriter(stream,fieldnames=list(rows[0]))
        writer.writeheader();writer.writerows(rows)


def _overlap(first, second):
    return first.is_relative_to(second) or second.is_relative_to(first)


@contextmanager
def _report_lock(destination):
    path=destination/'.report.lock'
    try:
        entry=path.lstat()
    except FileNotFoundError:
        entry=None
    if entry is not None and (not stat.S_ISREG(entry.st_mode) or entry.st_nlink!=1):
        raise ValueError('Report lock must be a private regular file')
    fd=os.open(path,os.O_RDWR|os.O_CREAT|os.O_NOFOLLOW|os.O_CLOEXEC|os.O_NONBLOCK,0o600)
    try:
        opened=os.fstat(fd);named=path.lstat()
        if (not stat.S_ISREG(opened.st_mode) or opened.st_nlink!=1 or
                (opened.st_dev,opened.st_ino)!=(named.st_dev,named.st_ino)):
            raise ValueError('Report lock file changed during opening')
        fcntl.flock(fd,fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def _case_directory(case_root,record):
    name=record['model_id'];sample=record['sample_index'];kind=record['kind'];mode=record['mode']
    if (name not in MODELS or type(sample) is not int or sample<0 or kind not in ('perf','trace') or
            type(mode) is not int or mode not in MODE_NAMES):
        raise ValueError('Unsupported saved case identity')
    expected=case_root/name/f'sample_{sample:04d}'/f'{kind}_{mode}'
    actual=Path(record['case_dir']).resolve()
    if actual!=expected or expected.resolve()!=expected:
        raise ValueError('Saved case directory does not belong to this measurement')
    return expected


def _verify_record(saved, prepared_root, build, binary, source_root, firmware_cache):
    directory=Path(saved['case_dir']).resolve()
    case=json.loads((directory/'case.json').read_text())
    identity=lambda value:(value['model_id'],value['sample_index'],value['kind'],value['mode'])
    if identity(case)!=identity(saved):
        raise ValueError('Saved result identity differs from its case')
    if case['mode_name']!=MODE_NAMES[case['mode']] or saved['mode_name']!=case['mode_name']:
        raise ValueError('Saved execution mode name differs from its mode')
    prepared=(prepared_root/case['model_id']).resolve()
    if Path(case['prepared_dir']).resolve()!=prepared:
        raise ValueError('Case refers to another prepared input directory')
    manifest=json.loads((prepared/'manifest.json').read_text())
    if manifest['name']!=case['model_id'] or prepared.name!=manifest['name']:
        raise ValueError('Prepared directory name differs from the model identity')
    samples=[sample for sample in manifest['samples'] if sample['sample_index']==case['sample_index']]
    if len(samples)!=1 or case['sample']!=samples[0] or case['model']!=manifest['model']:
        raise ValueError('Saved case differs from its prepared manifest')
    if (case['prepared_sha256']!=digest(prepared/'manifest.json') or
            case['data_mem_sha256']!=digest(directory/'data.mem') or
            case['expected_jobs']!=expected_jobs(manifest,case['mode'])):
        raise ValueError('Case inputs or expected hardware tasks differ')
    fw_dir=Path(case['firmware_dir']).resolve()
    if fw_dir not in firmware_cache:
        firmware_cache[fw_dir]=verify_firmware(fw_dir,source_root=source_root)
    firmware=firmware_cache[fw_dir]
    if not isinstance(firmware.get('source_sha256'),dict) or not firmware['source_sha256']:
        raise ValueError('Firmware source inventory is missing')
    if (case['firmware_elf_sha256']!=firmware['elf_sha256'] or
            saved['firmware_elf_sha256']!=firmware['elf_sha256'] or
            case['mode'] not in firmware['supported_modes'] or
            firmware['trace_enabled']!=(case['kind']=='trace')):
        raise ValueError('Saved result firmware does not match its case')
    simulator=json.loads((directory/'summary.json').read_text())
    if simulator!=saved['simulator']:
        raise ValueError('Saved simulator records differ from the simulator summary')
    command=simulator['command']
    if not command or Path(command[0]).resolve()!=binary:
        raise ValueError('Saved simulator command does not match the recorded build')
    if (type(simulator['returncode']) is not int or simulator['returncode']!=0 or
            simulator.get('timed_out',False) or simulator.get('status','completed')!='completed'):
        raise ValueError('Simulator execution did not finish successfully')
    parsed=parse_log(directory/'run.log')
    if parsed['passed'] is not True or any(parsed[key]!=simulator[key] for key in parsed):
        raise ValueError('Run log differs from saved simulator records')
    if saved.get('run_log_sha256') is not None and saved['run_log_sha256']!=digest(directory/'run.log'):
        raise ValueError('Run log SHA256 differs')
    for name,field in (('result.bin','result_sha256'),('output.bin','output_sha256'),('data.mem','data_memory_sha256')):
        if digest(directory/name)!=simulator[field]:
            raise ValueError('Saved simulator artifact differs: '+name)
    if simulator['firmware_memory_sha256']!=firmware['mem_sha256'] or simulator['simulator_sha256']!=build['binary_sha256']:
        raise ValueError('Saved firmware or simulator SHA256 differs')
    if build['profile']['bus_width']==64 and 'packed_memory' not in simulator:
        raise ValueError('Packed simulator memory metadata is missing')
    if 'packed_memory' in simulator:
        if digest(directory/'memory_axi64.mem')!=simulator['packed_memory']['sha256']:
            raise ValueError('Packed simulator memory differs')
    words=[word[0] for word in struct.iter_unpack('<I',(directory/'result.bin').read_bytes())]
    if words!=simulator['result_words']:
        raise ValueError('Saved result words differ from the binary result')
    profile=build['profile']
    cpu={key:profile[key] for key in CPU_PROFILES[profile['cpu_profile']]}
    cpu['cpu_icache']=profile['cpu_icache']
    dma=parsed['dma_profiles']
    valid_dma=(len(dma)==1 and dma[0]['dma_max_bytes']==profile['dma_max_bytes'] and
        dma[0]['bus_width']==profile['bus_width'] and dma[0]['read_first_latency']==profile['ram_read_first_latency'] and
        dma[0]['observed_ram_first_min']>=profile['ram_read_first_latency'] and
        dma[0]['max_read_burst_bytes']<=profile['dma_max_bytes'] and dma[0]['max_write_burst_bytes']<=profile['dma_max_bytes'])
    if parsed['cpu_profiles']!=[cpu] or not valid_dma:
        raise ValueError('Observed CPU or DMA configuration differs from the build')
    cfg=case['config'];abi=constants(source_root)
    expected_cfg=dict(magic=abi['MAGIC'],version=abi['VERSION'],mode=case['mode'],sample_index=case['sample_index'],
        model_address=abi['MODEL_ADDRESS'],model_bytes=manifest['model']['bytes'],
        input_address=abi['INPUT_ADDRESS'],input_bytes=case['sample']['input']['bytes'],
        golden_address=abi['GOLDEN_ADDRESS'],output_bytes=case['sample']['output']['bytes'],label=case['sample']['label'],
        expected_operators=len(manifest['graph']['nodes']),
        expected_conv_nodes=sum(node['op']=='CONV_2D' for node in manifest['graph']['nodes']),
        expected_fc_nodes=sum(node['op']=='FULLY_CONNECTED' for node in manifest['graph']['nodes']),
        flags=cfg['flags'],reserved=0)
    if cfg!=expected_cfg or cfg['flags'] not in (0,abi['FLAG_PS_RAW']):
        raise ValueError('Saved configuration differs from the prepared case')
    checked=validate_case(directory,case,firmware,simulator,latency=saved['ram_fixed_lat'],
                          window_lanes=profile['window_lanes'],write=False,source_root=source_root)
    for key in ('result','network','layers','trace','output_comparison','input_sha256','output_values'):
        if key in checked and checked[key]!=saved.get(key):
            raise ValueError('Saved decoded result differs from raw artifacts: '+key)
    if not checked['passed'] or any(saved.get('checks',{}).get(key) is not value for key,value in checked['checks'].items()):
        raise ValueError('Saved result does not pass repeated numerical and memory checks')
    value=dict(saved)
    value['passed']=saved.get('passed') is True and all(flag is True for flag in saved['checks'].values())
    value['report_revalidated']=True
    value['actual_input_sha256']=digest(directory/'input_after.bin')
    value['actual_output_sha256']=digest(directory/'output.bin')
    return value, (directory,fw_dir)


def _publish(destination, report, models, operators, layers):
    names=('models.csv','operators.csv','layers.csv','summary.json')
    def check_target():
        for name in names:
            path=destination/name
            if path.is_symlink():
                if path.readlink()!=Path('.report-current')/name:
                    raise FileExistsError('Report alias is not managed by this writer: '+str(path))
            elif path.exists():
                raise FileExistsError('Existing report is preserved; choose a new destination: '+str(path))
    check_target()
    destination.mkdir(parents=True,exist_ok=True)
    with _report_lock(destination):
        check_target()
        current=destination/'.report-current'
        if current.is_symlink():
            target=current.resolve()
            try:
                owned=json.loads((target/'manifest.json').read_text()).get('format')=='model-benchmark-report-v1'
            except (OSError,ValueError,AttributeError):
                owned=False
            if target.parent!=destination or not owned:
                raise FileExistsError('Existing report pointer is not owned by this writer')
        elif current.exists():
            raise FileExistsError('Existing report pointer is preserved')
        stage=Path(tempfile.mkdtemp(prefix='.pending-',dir=destination))
        final=destination/('report-'+stage.name.removeprefix('.pending-'))
        if final.exists():raise FileExistsError('Report generation already exists')
        report['report_directory']=str(final)
        for name,rows in (('models.csv',models),('operators.csv',operators),('layers.csv',layers)):
            write_csv(stage/name,rows)
        write_json(stage/'summary.json',report)
        write_json(stage/'manifest.json',{'format':'model-benchmark-report-v1',
            'sha256':{name:digest(stage/name) for name in ('models.csv','operators.csv','layers.csv','summary.json')}})
        for name in names:
            if not (destination/name).is_symlink():
                (destination/name).symlink_to(Path('.report-current')/name)
        (stage/'.pointer').symlink_to(final.name)
        stage.rename(final)
        (final/'.pointer').replace(current)
    return report


def pair(sw,hw):
    keys=('model_id','sample_index','input_sha256','ram_fixed_lat')
    if any(sw[k]!=hw[k] for k in keys) or sw['model']['sha256']!=hw['model']['sha256'] or sw['simulator']['simulator_sha256']!=hw['simulator']['simulator_sha256']:
        raise ValueError('Comparison requires identical model, input, simulator and RAM timing')
    if sw['output_comparison']['actual_sha256']!=hw['output_comparison']['actual_sha256']:
        raise ValueError('Software and hardware outputs differ')


def summarize(out,prepared_root,*,selection=None,destination=None,records=None,build_directory=None,
              source_root=ROOT,readonly=()):
    out=Path(out).resolve(); prepared_root=Path(prepared_root).resolve()
    source_root=Path(source_root).resolve()
    fingerprints={}
    def track(path):
        path=Path(path).resolve()
        value=digest(path)
        if path in fingerprints and fingerprints[path]!=value:
            raise ValueError('Read-only input changed while collecting report data: '+str(path))
        fingerprints[path]=value
        return path
    if (out/'run.json').is_file():track(out/'run.json')
    definition=json.loads((out/'run.json').read_text()) if (out/'run.json').is_file() else {}
    selection=selection or definition.get('selection')
    if selection is None:
        selection={'models':list(MODELS),'samples':{name:[s['sample_index'] for s in
            json.loads((prepared_root/name/'manifest.json').read_text())['samples']] for name in MODELS},
            'modes':[0,HARDWARE_MODE],'kinds':['perf','trace']}
    expected=selection_keys(selection)
    destination=resolve_build_directory(destination or out/'summary',root=ROOT)
    relative_root=definition.get('case_root','results/cases')
    if relative_root not in ('cases','results/cases'):
        raise ValueError('Unsupported case directory layout')
    case_root=out/relative_root
    if case_root.resolve()!=case_root:
        raise ValueError('Case directory must not redirect to another measurement')
    if records is None:
        paths=sorted(case_root.glob('*/*/*/result.json'))
        for path in paths:track(path)
        runs=[json.loads(path.read_text()) for path in paths]
        if any(_case_directory(case_root,row)!=path.parent for path,row in zip(paths,runs)):
            raise ValueError('Saved result location differs from its declared case')
    else:
        runs=list(records)
        for row in runs:_case_directory(case_root,row)
    keys=[(row['model_id'],row['sample_index'],row['kind'],row['mode']) for row in runs]
    if len(set(keys))!=len(keys) or not set(keys)<=expected:
        raise ValueError('Summary contains duplicate or unselected cases')
    build_path=Path(build_directory or definition.get('simulator_directory',out/'sim'))/'build.json'
    if not build_path.is_file():raise ValueError('Recorded simulator manifest is absent')
    track(build_path)
    build=json.loads(build_path.read_text())
    binary=track(build_path.parent/'obj/Vtb_model_benchmark')
    if (type(build.get('returncode')) is not int or build['returncode']!=0 or
            not isinstance(build.get('source_sha256'),dict) or not build['source_sha256'] or
            build.get('sources_unchanged_during_build') is not True or
            digest(binary)!=build['binary_sha256']):
        raise ValueError('Saved simulator build or executable does not pass validation')
    verify_sources(build,root=source_root)
    input_roots=[prepared_root,case_root.resolve(),build_path.parent.resolve(),
                 *(Path(path).resolve() for path in readonly)]
    if source_root!=ROOT:input_roots.append(source_root)
    for name in selection['models']:
        model_dir=(prepared_root/name).resolve()
        if not model_dir.is_relative_to(prepared_root):raise ValueError('Prepared model leaves its input root')
        track(model_dir/'manifest.json')
        validate_model(model_dir)
        if json.loads((model_dir/'manifest.json').read_text())['name']!=name or model_dir.name!=name:
            raise ValueError('Prepared directory name differs from the selected model')
    errors=[];firmware_cache={};verified=[]
    for saved in runs:
        directory=_case_directory(case_root,saved)
        input_roots.append(directory)
        try:
            for name in ('case.json','summary.json','run.log','result.bin','output.bin','data.mem',
                         'memory_axi64.mem','model_after.bin','input_after.bin','trace.txt'):
                if (directory/name).is_file():track(directory/name)
            for path in sorted((directory/'tensors').glob('tensor_*.bin')):track(path)
            case=json.loads((directory/'case.json').read_text())
            fw_dir=Path(case['firmware_dir']).resolve();input_roots.append(fw_dir)
            for name in ('firmware.json','cpu.elf','cpu.mem'):track(fw_dir/name)
            value, roots=_verify_record(saved,prepared_root,build,binary,source_root,firmware_cache)
            input_roots.extend(roots)
        except (OSError,ValueError,KeyError,TypeError,IndexError,AttributeError,RuntimeError,struct.error) as error:
            value=dict(saved,passed=False,report_revalidated=False,report_validation_error=str(error))
            errors.append({'case_dir':str(directory),'error':str(error)})
        verified.append(value)
    runs=verified
    for manifest in (build,*firmware_cache.values()):
        input_roots.extend((source_root/name).resolve() for name in manifest['source_sha256'])
        input_roots.extend(Path(name).resolve() for name in manifest.get('external_dependency_sha256',{}))
    input_roots.extend(fingerprints)
    if any(_overlap(destination,Path(path).resolve()) for path in input_roots):
        raise ValueError('Report output overlaps a read-only input')
    indexed={(r['model_id'],r['sample_index'],r['kind'],r['mode']):r for r in runs if r['passed'] is True}
    models=[];layers=[];operators=[]
    expected_dw=0
    for name in selection['models']:
        manifest=json.loads((prepared_root/name/'manifest.json').read_text())
        samples=selection['samples'][name]
        if not set(samples)<={row['sample_index'] for row in manifest['samples']}:
            raise ValueError('Summary requests absent prepared samples')
        expected_dw+=len(samples)*sum(node['op']=='DEPTHWISE_CONV_2D' for node in manifest['graph']['nodes'])
        complete_perf=[];complete_trace=[]
        for sample in samples:
            sw=indexed.get((name,sample,'perf',0));hw=indexed.get((name,sample,'perf',HARDWARE_MODE))
            if sw and hw:
                pair(sw,hw);complete_perf.append((sw,hw))
            sw=indexed.get((name,sample,'trace',0));hw=indexed.get((name,sample,'trace',HARDWARE_MODE))
            if not(sw and hw):continue
            pair(sw,hw)
            complete_trace.append((sw,hw))
            a={r['index']:r for r in sw['layers']};b={r['index']:r for r in hw['layers']}
            for node in manifest['graph']['nodes']:
                index=node['index'];left=a[index];right=b[index]
                x=left['cycles'];y=right['cycles']
                tensors=[r for run in (sw,hw) for r in run['trace']
                         if r['descriptor']['operator_index']==index]
                layers.append({'model':name,'sample':sample,'layer':index,'op':node['op'],
                    'input_shapes':json.dumps(node['input_shapes'],separators=(',',':')),
                    'output_shapes':json.dumps(node['output_shapes'],separators=(',',':')),
                    'sw_cycles':x,'hw_cycles':y,'speedup':x/y,
                    'sw_share_percent':100*x/sw['result']['invoke_cycles'],
                    'hw_share_percent':100*y/hw['result']['invoke_cycles'],
                    'hw_jobs':right['jobs'],'hw_busy_cycles':right['npu_busy_cycles'],
                    'hw_done':right['done_jobs'],'hw_conv_jobs':right['conv_jobs'],
                    'hw_dw_jobs':right['dw_jobs'],'hw_pool_jobs':right['pool_jobs'],
                    'hw_add_jobs':right['add_jobs'],'hw_add_done':right['add_done'],
                    'hw_gemm_jobs':right['gemm_jobs'],'hw_vector_jobs':right['vector_jobs'],
                    'execution':'hardware' if right['jobs'] else 'cpu',
                    'hw_read_bytes':right['npu_read_bytes'],'hw_write_bytes':right['npu_write_bytes'],
                    'output_exact':bool(tensors) and all(r['passed'] for r in tensors)})
        if complete_perf:
            a=[s['result']['invoke_cycles'] for s,h in complete_perf]
            b=[h['result']['invoke_cycles'] for s,h in complete_perf]
            target=1000
            models.append({'model':name,'samples':len(a),'sw_cycles_mean':mean(a),
                'hw_cycles_mean':mean(b),'speedup':sum(a)/sum(b),
                'minimum_sample_speedup':min(x/y for x,y in zip(a,b)),
                'target_speedup':target,
                'target_met':all(x/y>=target for x,y in zip(a,b)),
                'hw_jobs_per_inference':mean(h['network']['jobs'] for s,h in complete_perf),
                'model_sha256':manifest['model']['sha256']})
        for op in sorted({r['op'] for r in layers if r['model']==name}):
            selected=[r for r in layers if r['model']==name and r['op']==op]
            count=len({r['sample'] for r in selected})
            x=sum(r['sw_cycles'] for r in selected);y=sum(r['hw_cycles'] for r in selected)
            operators.append({'model':name,'op':op,'samples':count,
                'nodes_per_inference':len(selected)//count,'sw_cycles_mean':x/count,
                'hw_cycles_mean':y/count,'speedup':x/y,
                'minimum_layer_speedup':min(r['speedup'] for r in selected),
                'sw_share_percent':sum(r['sw_share_percent'] for r in selected)/count,
                'hw_share_percent':sum(r['hw_share_percent'] for r in selected)/count,
                'hw_jobs_per_inference':sum(r['hw_jobs'] for r in selected)/count,
                'hw_add_jobs_per_inference':sum(r['hw_add_jobs'] for r in selected)/count,
                'hw_add_done_per_inference':sum(r['hw_add_done'] for r in selected)/count,
                'hardware_nodes_per_inference':sum(r['execution']=='hardware' for r in selected)/count,
                'cpu_nodes_per_inference':sum(r['execution']=='cpu' for r in selected)/count})
        if complete_trace:
            software_residual=[s['result']['invoke_cycles']-sum(r['cycles'] for r in s['layers'])
                               for s,h in complete_trace]
            hardware_residual=[h['result']['invoke_cycles']-sum(r['cycles'] for r in h['layers'])
                               for s,h in complete_trace]
            if min(software_residual+hardware_residual)<0:
                raise ValueError('Operator intervals exceed the profiled Invoke interval')
            operators.append({'model':name,'op':'framework_and_profiling','samples':len(complete_trace),
                'nodes_per_inference':0,'sw_cycles_mean':mean(software_residual),
                'hw_cycles_mean':mean(hardware_residual),
                'speedup':sum(software_residual)/sum(hardware_residual) if sum(hardware_residual) else '',
                'minimum_layer_speedup':'',
                'sw_share_percent':mean(100*x/s['result']['invoke_cycles']
                    for x,(s,h) in zip(software_residual,complete_trace)),
                'hw_share_percent':mean(100*y/h['result']['invoke_cycles']
                    for y,(s,h) in zip(hardware_residual,complete_trace)),
                'hw_jobs_per_inference':0,'hw_add_jobs_per_inference':0,'hw_add_done_per_inference':0,
                'hardware_nodes_per_inference':0,'cpu_nodes_per_inference':0})
    dw=[r for r in layers if r['op']=='DEPTHWISE_CONV_2D']
    paired=0 in selection['modes'] and HARDWARE_MODE in selection['modes']
    for name in selection['models']:validate_model(prepared_root/name)
    verify_sources(build,root=source_root)
    for directory in firmware_cache:verify_firmware(directory,source_root=source_root)
    if any(digest(path)!=value for path,value in fingerprints.items()):
        raise ValueError('Read-only inputs changed while generating the report')
    for name in ('input_sha256','asset_input_sha256'):
        if any(digest(path)!=value for path,value in definition.get(name,{}).items()):
            errors.append({'error':'Recorded run inputs differ: '+name})
    report={'functional_passed':bool(runs) and not errors and all(r['passed'] is True for r in runs) and definition.get('inputs_verified',True),
        'complete':bool(expected) and set(keys)==expected,'expected_runs':len(expected),'completed_runs':len(runs),
        'selection':selection,
        'records_verified':bool(runs) and not errors,'validation_errors':errors,
        'models':models,'operators':operators,'layers':layers,
        'dw_all_layers_above_20x':(len(dw)==expected_dw and all(r['speedup']>20 for r in dw))
                                 if paired and 'trace' in selection['kinds'] and expected_dw else None,
        'dw_layer_input_pairs':len(dw),
        'dw_aggregate_speedup':sum(r['sw_cycles'] for r in dw)/sum(r['hw_cycles'] for r in dw) if dw else None,
        'dw_minimum_layer_speedup':min(r['speedup'] for r in dw) if dw else None,
        'model_targets_met':(len(models)==len(selection['models']) and all(
            r['target_met'] is True and r['samples']==len(selection['samples'][r['model']]) for r in models))
                            if paired and 'perf' in selection['kinds'] else None,
        'soc_profile':build['profile'] if build else None,
        'simulator_sha256':build['binary_sha256'] if build else None,
        'picorv32_commit':build['picorv32_commit'] if build else None,
        'rounding_mode':'nearest_even','bus_width':build['profile']['bus_width'] if build else None,'systolic_size':16,
        'vector_pes':build['profile']['vector_pe_count'] if build else None,
        'ram_bytes':2097152,'measurement':'Full Invoke cycles from performance firmware; operator shares from separate profiling firmware',
        'runs':[{'model':r['model_id'],'prepared_sample_index':r['sample_index'],'kind':r['kind'],
                 'input_sha256':r.get('actual_input_sha256') if r.get('report_revalidated') else None,
                 'output_sha256':r.get('actual_output_sha256') if r.get('report_revalidated') else None,
                 'mode':r['mode_name'],'passed':r['passed'],'case_dir':r['case_dir']} for r in runs]}
    return _publish(destination,report,models,operators,layers)

def main(argv=None):
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path,required=True)
    parser.add_argument('--prepared',type=Path,required=True)
    parser.add_argument('--report-out',type=Path,help='独立报告父目录，默认位于build内')
    parser.add_argument('--source-root',type=Path,default=ROOT,help='保存构建所使用的只读源码仓库')
    args=parser.parse_args(argv)
    parent=resolve_build_directory(args.report_out or ROOT/'build/verification/tflm/model_benchmark/reports',root=ROOT)
    inputs=(args.out.resolve(),args.prepared.resolve())
    if any(_overlap(parent,path) for path in inputs):
        parser.error('Report output must be separate from input directories')
    value=summarize(args.out,args.prepared,destination=parent,source_root=args.source_root,readonly=inputs)
    print('报告目录：'+value['report_directory'])
    print(json.dumps({k:v for k,v in value.items() if k not in ('layers','runs')},indent=2))
    return 0 if value['functional_passed'] and value['complete'] else 1


if __name__=='__main__':
    raise SystemExit(main())
