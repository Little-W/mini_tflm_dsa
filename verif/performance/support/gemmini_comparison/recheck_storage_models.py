#!/usr/bin/env python3
"""保留仿真原始文件，重新验证完整模型输出、窗口计数和 INT32 部分和。"""
from __future__ import annotations

import argparse
from contextlib import contextmanager
import importlib.util
import inspect
import stat
import tempfile
import json
from pathlib import Path
import sys
sys.dont_write_bytecode = True


def read(path):
    return json.loads(path.read_text())


def require(condition, message):
    if not condition:
        raise ValueError(message)


def _readonly_interface(function):
    signature=inspect.signature(function)
    parameter=signature.parameters.get('write')
    if parameter is None or parameter.kind not in (inspect.Parameter.KEYWORD_ONLY,inspect.Parameter.POSITIONAL_OR_KEYWORD):
        raise ValueError('Validator requires an explicit write=False interface: '+function.__name__)
    return signature


def _readonly_call(function,*args,**kwargs):
    signature=_readonly_interface(function)
    kwargs['write']=False
    signature.bind(*args,**kwargs)
    return function(*args,**kwargs)


def _snapshot(roots,digest):
    roots=sorted({Path(path).resolve() for path in roots})
    roots=[path for path in roots if not any(path!=other and path.is_relative_to(other) for other in roots)]
    result={}
    for root in roots:
        require(root.exists(),'Read-only input is missing: '+str(root))
        entries=[root,*sorted(root.rglob('*'))] if root.is_dir() else [root]
        for path in entries:
            info=path.lstat()
            entry={'device':info.st_dev,'inode':info.st_ino,'mtime_ns':info.st_mtime_ns,'ctime_ns':info.st_ctime_ns}
            if path.is_symlink():
                require(not path.is_dir(),'Read-only directory links are unsupported: '+str(path))
                entry['link']=str(path.readlink())
                require(path.is_file(),'Read-only file link is invalid: '+str(path))
                entry['sha256']=digest(path)
                target=path.stat();entry['target_mtime_ns']=target.st_mtime_ns;entry['target_ctime_ns']=target.st_ctime_ns
            elif stat.S_ISREG(info.st_mode):entry.update(bytes=info.st_size,sha256=digest(path))
            elif stat.S_ISDIR(info.st_mode):entry['directory']=True
            else:raise ValueError('Unsupported read-only input type: '+str(path))
            result[str(path)]=entry
    return result


@contextmanager
def _preserve_inputs(roots,digest):
    before=_snapshot(roots,digest)
    try:
        yield before
    finally:
        require(_snapshot(roots,digest)==before,'Read-only assets changed during revalidation')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repo', type=Path, required=True)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--report-out', type=Path, help='新的build内报告父目录')
    args = parser.parse_args()
    repo, out = args.repo.resolve(), args.out.resolve()
    program_root = Path(__file__).resolve().parents[4]
    build_root = (program_root/'build').resolve()
    parent = (args.report_out or build_root/'verification/tflm/model_benchmark/recheck').resolve()
    if not build_root.is_relative_to(program_root) or build_root==program_root or not parent.is_relative_to(build_root):
        raise ValueError('Recheck reports must remain inside the current repository build directory')
    if parent.is_relative_to(out) or out.is_relative_to(parent):
        raise ValueError('Recheck output must be separate from the saved measurement')
    sys.path.insert(0, str(repo))
    support = repo / 'verif/tflm/model_benchmark/support'
    if not support.is_dir():
        support = repo / 'verif/tflm/model_benchmark/support'
    sys.path.insert(0, str(support))
    entry_dir = repo / 'verif/tflm/model_benchmark'
    if not (entry_dir / 'run.py').is_file():
        entry_dir = repo / 'verif/tflm/model_benchmark/support'
    sys.path.insert(0, str(entry_dir))
    ps_support = repo / 'verif/ps/support/ps_compression'
    if not ps_support.is_dir():
        ps_support = repo / 'verif/ps/cases/ps_compression'
    sys.path.insert(0, str(ps_support))
    spec = importlib.util.spec_from_file_location('recheck_model_runner', entry_dir / 'run.py')
    bench = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(bench)
    from verify_storage_models import parse_log, verify_window_jobs

    ps_path = repo / 'verif/ps/soc/run.py'
    if not ps_path.is_file():
        ps_path = repo / 'verif/ps/soc/run.py'
    spec = importlib.util.spec_from_file_location('recheck_ps_rows', ps_path)
    ps_runner = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = ps_runner
    spec.loader.exec_module(ps_runner)
    _readonly_interface(bench.validate_case)
    _readonly_interface(ps_runner.validate_result)
    original_write = bench.write_json
    def write_copy(path, value):
        path = Path(path).resolve()
        if not path.is_relative_to(out):
            raise ValueError('Recheck output path does not belong to its measurement')
        original_write(report_out/path.relative_to(out), value)
    spec = importlib.util.spec_from_file_location('current_model_report', program_root/'verif/tflm/model_benchmark/report.py')
    report = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(report)
    settings_path = out / 'settings_hw_perf_trace.json'
    settings = read(settings_path)
    build = read(out / 'sim/build.json')
    binary = out / 'sim/obj/Vtb_model_benchmark'
    require(build['returncode'] == 0 and build['sources_unchanged_during_build'], '仿真器构建尚未通过')
    require(bench.digest(binary) == build['binary_sha256'], '仿真二进制与构建记录不一致')
    bench.verify_sources(build)
    lanes = build['profile'].get('window_lanes')
    require(type(lanes) is int and lanes > 0, '构建记录缺少有效窗口并行数')
    requested = settings['arguments']
    models = requested['models'] or list(settings['prepared_manifest_sha256'])
    expected = {(model, sample, kind, 63 if mode == 'hw' else 0)
                for model in models for sample in requested['samples']
                for kind in requested['kinds'] for mode in requested['modes']}
    paths = sorted((out / 'results/cases').glob('*/*/*/result.json'))
    saved = [read(path) for path in paths]
    require({(row['model_id'], row['sample_index'], row['kind'], row['mode']) for row in saved} == expected
            and len(saved) == len(expected), '完整模型运行数量与请求不一致')
    validation_sources = {str(path.relative_to(repo) if path.is_relative_to(repo) else path): bench.digest(path) for path in (
        entry_dir / 'run.py', Path(__file__).resolve(),
        Path(__file__).resolve().parent / 'verify_storage_models.py')}
    ps_hash = bench.digest(ps_path)
    cases=[read(path.parent/'case.json') for path in paths]
    readonly_roots={out,Path(requested['prepared']).resolve()}
    for result_path,old,case in zip(paths,saved,cases):
        require(report._case_directory(out/'results/cases',old)==result_path.parent,
                '保存结果所属目录与测量目录不同')
        readonly_roots.update((Path(case['firmware_dir']).resolve(),Path(case['prepared_dir']).resolve()))
    protected=readonly_roots|({repo} if repo!=program_root else set())
    require(not any(parent.is_relative_to(path) or path.is_relative_to(parent) for path in protected),
            '新报告目录与只读资产重叠')
    with _preserve_inputs(readonly_roots,bench.digest) as before:
        parent.mkdir(parents=True,exist_ok=True)
        report_out=Path(tempfile.mkdtemp(prefix='recheck-',dir=parent))
        original_write(report_out/'sim/build.json',build)
        records=[]
        for result_path,old,case in zip(paths,saved,cases):
            directory=result_path.parent
            fw=read(Path(case['firmware_dir'])/'firmware.json')
            bench.verify_sources(fw)
            simulator=read(directory/'summary.json')
            require(simulator['simulator_sha256']==build['binary_sha256'],'运行的仿真二进制不同')
            require(bench.digest(Path(case['firmware_dir'])/'cpu.mem')==simulator['firmware_memory_sha256']==fw['mem_sha256'],
                    '运行固件内存映像不同')
            require(bench.digest(Path(case['firmware_dir'])/'cpu.elf')==case['firmware_elf_sha256']==fw['elf_sha256'],
                    '运行固件 ELF 不同')
            for filename,field in (('result.bin','result_sha256'),('output.bin','output_sha256'),('data.mem','data_memory_sha256')):
                require(bench.digest(directory/filename)==simulator[field],'原始运行文件不同：'+filename)
            require(bench.digest(directory/'memory_axi64.mem')==simulator['packed_memory']['sha256'],'打包 RAM 映像不同')
            parsed=parse_log(directory/'run.log')
            for key,value in parsed.items():require(simulator[key]==value,'日志计数与保存记录不同：'+key)
            network=[row for row in parsed['counters'] if row['scope']=='network']
            require(len(network)==1,'需要一个完整网络计时间隔')
            verify_window_jobs(parsed['window_jobs'],network[0],build['profile'])
            options={'latency':old['ram_fixed_lat'],'window_lanes':lanes}
            if 'source_root' in inspect.signature(bench.validate_case).parameters:options['source_root']=repo
            result=_readonly_call(bench.validate_case,directory,case,fw,simulator,**options)
            if case['mode']:result=_readonly_call(ps_runner.validate_result,result,'raw',binary,ps_hash)
            for key in ('host_seconds','experiment_runner_sha256','source_commit','hardware_profile'):result[key]=old[key]
            result['validation_source_sha256']=validation_sources
            require(result['passed'] and all(result['checks'].values()),'完整模型验证未通过：'+str(directory))
            write_copy(result_path,result)
            records.append(result)
        settings['validation_source_sha256']=validation_sources
        write_copy(settings_path,settings)
        selection={'models':list(models),'samples':{name:list(requested['samples']) for name in models},
                   'modes':[63 if mode=='hw' else 0 for mode in requested['modes']],'kinds':list(requested['kinds'])}
        summary=report.summarize(out,Path(requested['prepared']),selection=selection,records=records,
                                 destination=report_out/'summary',source_root=repo)
        label='_'.join(requested['modes'])+'_'+'_'.join(requested['kinds'])
        progress=[{'model':row['model_id'],'sample':row['sample_index'],'kind':row['kind'],'mode':row['mode_name'],
                   'passed':row['passed'],'invoke_cycles':row['result']['invoke_cycles'],
                   'init_cycles':row['result']['init_cycles'],'case_dir':row['case_dir']} for row in records]
        write_copy(out/f'progress_{label}.json',dict(completed_cases=len(records),cases=progress))
        outcome=dict(functional_passed=summary['functional_passed'],
            complete_requested_suite=summary['functional_passed'] and len(records)==len(expected),
            complete_software_hardware_suite=summary['complete'],completed_requested_cases=len(records),
            expected_requested_cases=len(expected),models=summary['models'])
        write_copy(out/f'outcome_{label}.json',outcome)
        require(_snapshot(readonly_roots,bench.digest)==before,'只读资产在重新验证期间发生变化')
        raw_hashes={path:entry['sha256'] for path,entry in before.items() if 'sha256' in entry}
        verification=dict(passed=summary['functional_passed'] and summary['complete'],checked_runs=len(records),
            window_lanes=lanes,simulator_sha256=build['binary_sha256'],validation_source_sha256=validation_sources,
            raw_artifacts_unchanged=True,raw_artifact_sha256=raw_hashes,input_snapshot=before,json_assets_included=True)
    write_copy(out/'revalidation.json',verification)
    print(json.dumps({key:verification[key] for key in ('passed','checked_runs','window_lanes','raw_artifacts_unchanged')}))
    print('报告目录：'+str(report_out))
    return 0 if verification['passed'] else 1


if __name__ == '__main__':
    raise SystemExit(main())
