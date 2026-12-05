#!/usr/bin/env python3
"""Build and measure four complete networks with identical SoC resources."""
from __future__ import annotations
import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import json
from pathlib import Path
import time
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path[:0] = [str(ROOT), str(ROOT / 'verif/tflm/model_benchmark/support')]

from build_firmware import build_firmware
from build_sim import CPU_PROFILES, build_sim, shared_configuration
from model_data import MODELS, validate_model
from verif.tflm.model_benchmark.run import (
    HARDWARE_MODE, case_for_run, digest, execute_case, prepare_output, run_lock,
    select_samples, unique, verify_firmware, write_json)
from build_paths import resolve_build_directory
from verif.tflm.model_benchmark.report import summarize


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--out', type=Path, required=True)
    p.add_argument('--prepared', type=Path, required=True)
    p.add_argument('--gcc', default='riscv-none-elf-gcc')
    p.add_argument('--verilator', default='verilator')
    p.add_argument('--picorv32', type=Path)
    p.add_argument('--cpu-profile', choices=CPU_PROFILES, default='performance')
    p.add_argument('--icache', type=int, choices=(0,1), default=1)
    p.add_argument('--first-read-latency',type=int,default=8)
    p.add_argument('--bus-width', type=int, choices=(32,64), default=64)
    p.add_argument('--ia-cache-blocks', type=int)
    p.add_argument('--ps-storage-rows', type=int, default=799)
    p.add_argument('--s16-output-banks', type=int, default=4)
    p.add_argument('--ps-pool-bytes', type=int)
    p.add_argument('--ps-frame-count', type=int)
    p.add_argument('--force-raw', action=argparse.BooleanOptionalAction, default=None)
    p.add_argument('--shared-bank-bytes', type=int, choices=(2048,4096,8192))
    p.add_argument('--shared-bank-count', type=int, choices=range(6,10))
    p.add_argument('--jobs', type=int, default=1)
    p.add_argument('--run-jobs', type=int, default=4)
    p.add_argument('--models', nargs='+', choices=MODELS, default=list(MODELS))
    p.add_argument('--modes', nargs='+', choices=('sw','hw'), default=['sw','hw'])
    p.add_argument('--kinds', nargs='+', choices=('perf','trace'), default=['perf','trace'])
    p.add_argument('--samples', nargs='+', type=int)
    p.add_argument('--skip-build', action='store_true')
    p.add_argument('--build-root', type=Path, help='--skip-build使用的只读构建资产目录')
    p.add_argument('--build-only', action='store_true')
    p.add_argument('--resume', action='store_true')
    p.add_argument('--latency', type=int, default=0)
    p.add_argument('--cycle-limit', type=int, default=4000000000)
    p.add_argument('--seconds-limit', type=int, default=10800)
    a = p.parse_args()
    if a.jobs < 1 or a.run_jobs < 1:
        p.error('Job counts must be positive')
    if a.cycle_limit < 1 or a.seconds_limit < 1 or a.latency < 0:
        p.error('Timeouts must be positive and latency must be nonnegative')
    for name in ('models','modes','kinds'):
        unique(getattr(a, name), name)
    if a.samples is not None:unique(a.samples, 'samples')
    if a.skip_build and a.build_root is None and not a.resume:
        p.error('--skip-build requires an explicit --build-root')
    if a.build_root is not None and not (a.skip_build or a.resume):
        p.error('--build-root requires --skip-build or --resume')
    if a.ps_frame_count is not None and not 1 <= a.ps_frame_count <= 64:
        p.error('--ps-frame-count must be in 1..64')
    try:
        storage = shared_configuration(ps_pool_bytes=a.ps_pool_bytes, hardware_raw=a.force_raw,
            shared_bank_bytes=a.shared_bank_bytes, shared_bank_count=a.shared_bank_count,
            ia_cache_blocks=a.ia_cache_blocks, ps_frame_count=a.ps_frame_count)
    except ValueError as error:
        p.error(str(error))
    for name, value in storage.items():
        setattr(a, 'force_raw' if name == 'hardware_raw' else name, value)
    prepared_root = a.prepared.resolve()
    prepared = {}
    selected_samples = {}
    for name in a.models:
        model_dir=(prepared_root/name).resolve()
        if not model_dir.is_relative_to(prepared_root) or model_dir.name!=name:
            raise ValueError('Prepared model directory leaves or redirects its selected input')
        validate_model(prepared_root/name)
        prepared[name] = json.loads((prepared_root/name/'manifest.json').read_text())
        if prepared[name]['name'] != name:
            raise ValueError('Prepared model identity differs from its directory')
        selected_samples[name] = select_samples(prepared[name], a.samples)
    inputs = {str((prepared_root/name/'manifest.json').resolve()):digest(prepared_root/name/'manifest.json')
              for name in a.models}
    inputs[str(Path(__file__).resolve())] = digest(__file__)
    inputs[str(Path(__file__).with_name('run.py').resolve())] = digest(Path(__file__).with_name('run.py'))
    inputs[str(Path(__file__).with_name('report.py').resolve())] = digest(Path(__file__).with_name('report.py'))
    assets = resolve_build_directory(a.build_root) if a.build_root is not None else None
    if assets is not None and not assets.is_dir():
        p.error('--build-root must name an existing directory')
    readonly = [prepared_root] + ([assets] if assets is not None and not a.resume else [])
    out = prepare_output(a.out, resume=a.resume, readonly=readonly)
    with run_lock(out):
        return _execute(a, out, prepared_root, prepared, selected_samples, inputs, assets)


def _execute(a, out, prepared_root, prepared, selected_samples, inputs, assets):
    selection = {'models':a.models, 'samples':{name:[row['sample_index'] for row in selected_samples[name]]
                 for name in a.models}, 'modes':[HARDWARE_MODE if mode=='hw' else 0 for mode in a.modes],
                 'kinds':a.kinds}
    parameters = {name:getattr(a,name) for name in ('cpu_profile','icache','bus_width','first_read_latency',
        'ia_cache_blocks','ps_storage_rows','s16_output_banks','ps_pool_bytes','ps_frame_count',
        'force_raw','shared_bank_bytes','shared_bank_count','latency')}
    previous = json.loads((out/'run.json').read_text()) if a.resume else None
    if a.resume:
        for key, value in (('entrypoint','suite'),('selection',selection),('parameters',parameters),
                           ('prepared_root',str(prepared_root)),('input_sha256',inputs)):
            if previous.get(key) != value:
                raise ValueError('Resume selection or inputs differ: ' + key)
        recorded_assets = resolve_build_directory(previous['assets_root'])
        if assets is not None and assets != recorded_assets:
            raise ValueError('Resume build root differs from the recorded assets')
        assets = recorded_assets
    assets = assets or out
    if assets != out and (assets.is_relative_to(out) or out.is_relative_to(assets)):
        raise ValueError('Read-only build assets must be separate from the new run')
    definition = {'entrypoint':'suite','selection':selection,'parameters':parameters,
                  'prepared_root':str(prepared_root),'input_sha256':inputs,'assets_root':str(assets),
                  'simulator_directory':str(assets/'sim'),'case_root':'results/cases','inputs_verified':False}
    if not a.resume:write_json(out/'run.json', definition)
    print(f'输出目录：{out}', flush=True)
    reuse_build = a.skip_build or a.resume
    binary = build_sim(assets/'sim', a.verilator, a.jobs, skip=reuse_build,
                       icache=a.icache, ram_words=524288, pe_count=8, picorv32=a.picorv32,
                       ia_cache_blocks=a.ia_cache_blocks,ps_storage_rows=a.ps_storage_rows,
                       s16_output_banks=a.s16_output_banks,cpu_profile=a.cpu_profile,
                       bus_width=a.bus_width,first_read_latency=a.first_read_latency,
                       ps_pool_bytes=a.ps_pool_bytes,ps_frame_count=a.ps_frame_count,hardware_raw=a.force_raw,
                       shared_bank_bytes=a.shared_bank_bytes,shared_bank_count=a.shared_bank_count)
    firmwares = {}
    for mode in a.modes:
        for kind in a.kinds:
            directory = assets/f'firmware_{mode}_{kind}'
            if reuse_build:
                manifest = verify_firmware(directory)
            else:
                manifest = build_firmware(directory, a.gcc, hardware=mode=='hw',
                    trace=kind=='trace', jobs=a.jobs, object_cache=out/'firmware_objects',
                    ps_pool_bytes=a.ps_pool_bytes,force_raw=a.force_raw,
                    ia_cache_blocks=a.ia_cache_blocks if a.ps_pool_bytes else None,
                    ps_frame_count=a.ps_frame_count)
            if (manifest['passed'] is not True or manifest['supported_modes'] != ([HARDWARE_MODE] if mode=='hw' else [0]) or
                manifest['trace_enabled'] != (kind=='trace') or manifest['hardware'] != (mode=='hw') or
                manifest.get('rounding_mode') != 'nearest_even' or
                manifest.get('application_source') not in ('verif/tflm/model_benchmark/support/firmware.cc',
                                                           'verif/tflm/cases/model_benchmark/firmware.cc') or
                manifest['arena_bytes'] != 512*1024 or
                manifest['compile_defines']['DSA_IA_CACHE_BLOCKS'] != a.ia_cache_blocks or
                manifest['compile_defines']['DSA_PS_ADAPTIVE_W'] != 1 or
                manifest['compile_defines']['DSA_DEFAULT_DATAFLOW'] != 2 or
                (a.ps_frame_count is not None and manifest['compile_defines']['DSA_PS_FRAME_COUNT'] != a.ps_frame_count) or
                manifest['compile_defines']['DSA_PS_POOL_BYTES'] != a.ps_pool_bytes or
                manifest['compile_defines']['DSA_PS_FORCE_RAW'] != int(a.force_raw)):
                raise RuntimeError('Firmware mode does not match the selected build')
            firmwares[mode,kind] = directory,manifest
    build_hashes = {mode+'_'+kind:fw['elf_sha256'] for (mode,kind),(_,fw) in firmwares.items()}
    asset_inputs = {str(path):digest(path) for path in (Path(binary),Path(binary).parents[1]/'build.json')}
    for directory, _ in firmwares.values():
        asset_inputs.update({str(directory/name):digest(directory/name) for name in ('firmware.json','cpu.elf','cpu.mem')})
    if a.resume and (previous.get('simulator_sha256') != digest(binary) or previous.get('firmware_sha256') != build_hashes or
                     previous.get('asset_input_sha256') != asset_inputs):
        raise ValueError('Resume build payloads differ from the recorded assets')
    definition.update(simulator_sha256=digest(binary), firmware_sha256=build_hashes, asset_input_sha256=asset_inputs)
    write_json(out/'run.json', definition)
    if a.build_only:
        print('MODEL_BENCHMARK_BUILD_PASS', flush=True)
        return 0
    work = []
    for mode in a.modes:
        for kind in a.kinds:
            fw_directory, fw = firmwares[mode,kind]
            for name, model in prepared.items():
                for sample in selected_samples[name]:
                    directory = out/'results/cases'/name/f'sample_{sample["sample_index"]:04d}'/f'{kind}_{HARDWARE_MODE if mode=="hw" else 0}'
                    case, reused = case_for_run(directory,prepared_root/name,model,sample,
                        HARDWARE_MODE if mode=='hw' else 0,fw_directory,fw,binary,
                        latency=a.latency,resume=a.resume,ps_force_raw=a.force_raw)
                    if not reused:work.append((directory,case,fw))
    def execute(item):
        directory,case,fw = item
        start = time.monotonic()
        value = execute_case(binary,directory,case,fw,latency=a.latency,
            cycle_limit=a.cycle_limit,seconds_limit=a.seconds_limit)
        value['host_seconds']=time.monotonic()-start
        write_json(directory/'result.json',value)
        return value
    with ThreadPoolExecutor(max_workers=a.run_jobs) as pool:
        for future in as_completed([pool.submit(execute,item) for item in work]):
            value=future.result()
            print(json.dumps({'model':value['model_id'],'sample':value['sample_index'],
                'mode':value['mode_name'],'kind':value['kind'],'passed':value['passed'],
                'cycles':value.get('result',{}).get('invoke_cycles'),
                'seconds':round(value['host_seconds'],2),
                'failed_checks':[key for key,ok in value['checks'].items() if not ok],
                'failure':value.get('failure')}),flush=True)
            summarize(out,prepared_root)
    for name in a.models:validate_model(prepared_root/name)
    for directory, _ in firmwares.values():verify_firmware(directory)
    if any(digest(path) != value for path,value in {**inputs,**asset_inputs}.items()):
        raise ValueError('Read-only inputs changed during execution')
    definition['inputs_verified'] = True
    write_json(out/'run.json', definition)
    result=summarize(out,prepared_root)
    return 0 if result['functional_passed'] and result['complete'] else 1

if __name__=='__main__':
    raise SystemExit(main())
