#!/usr/bin/env python3
"""在独立构建目录中执行算子性能测量及结果检查。"""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment


def record_build_inputs(run, component, name, collected):
    manifest = json.loads((run / component / 'build.json').read_text())
    if (type(manifest.get('returncode')) is not int or manifest['returncode'] != 0 or
            manifest.get('sources_unchanged_during_build') is not True or
            not isinstance(manifest.get('source_sha256'), dict) or not manifest['source_sha256']):
        raise ValueError('构建输入检查未通过：' + name + '/' + component)
    binary = run / component / ('obj/Vtb_latest_operators' if component == 'sim' else 'planner.so')
    if not binary.is_file() or hashlib.sha256(binary.read_bytes()).hexdigest() != manifest.get('binary_sha256'):
        raise ValueError('构建程序摘要不一致：' + name + '/' + component)
    collected[str(binary)] = manifest['binary_sha256']
    for path, checksum in manifest['source_sha256'].items():
        actual = Path(path)
        if not actual.is_absolute() or not actual.is_file() or hashlib.sha256(actual.read_bytes()).hexdigest() != checksum:
            raise ValueError('构建输入摘要不一致：' + path)
        if path in collected and collected[path] != checksum:
            raise ValueError('不同阶段的构建输入不一致：' + path)
        collected[path] = checksum


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('repo', 'reference-root', 'workloads', 'supplementary-workloads', 'exact-workloads',
                 'public-replay', 'old-fast', 'old-default', 'regression-reference', 'out'):
        parser.add_argument('--' + name, type=Path, required=True)
    parser.add_argument('--commit', required=True)
    parser.add_argument('--capacity', type=Path)
    parser.add_argument('--verilator', default='verilator')
    parser.add_argument('--bank-bytes', type=int, choices=(2048, 4096, 8192), default=4096)
    parser.add_argument('--bank-count', type=int, choices=(6, 7, 8, 9), default=9)
    parser.add_argument('--cache-bytes', type=int, default=65536)
    parser.add_argument('--pe-count', type=int, choices=(8, 16), default=16)
    parser.add_argument('--prepare-only', action='store_true')
    parser.add_argument('--reuse-built-simulator', action='store_true')
    args = parser.parse_args()
    if args.reuse_built_simulator:
        parser.error('此入口不支持复用构建')
    out = resolve_build_directory(args.out)
    inputs = {name: value.resolve() for name, value in vars(args).items()
              if isinstance(value, Path) and name != 'out'}
    missing = [str(path) for path in inputs.values() if not path.exists()]
    if missing:
        parser.error('缺少输入：' + ', '.join(missing))
    repo = inputs['repo']
    if repo != ROOT:
        parser.error('此入口仅支持当前工程源码目录')
    entries = (repo / 'verif/performance/operators/run.py',
               repo / 'verif/performance/support/gemmini_comparison/run_storage_operators.py')
    if not any(path.is_file() for path in entries):
        parser.error('被测仓库缺少共同算子入口：' + str(repo))
    required = [inputs['reference_root'] / 'scripts/memory_service/axi_memory.sv',
                inputs['reference_root'] / 'scripts/memory_service/source_manifest.json',
                inputs['workloads'] / 'gemm/workloads.json',
                inputs['workloads'] / 'conv/workloads.json']
    absent = [str(path) for path in required if not path.is_file()]
    if absent:
        parser.error('缺少测试输入文件：' + ', '.join(absent))
    protected = [path for name, path in inputs.items() if name != 'repo' or path != ROOT]
    if out == (ROOT / 'build').resolve() or any(out.is_relative_to(p) or p.is_relative_to(out) for p in protected):
        parser.error('输出目录必须与输入目录分离')
    if out.exists() and (not out.is_dir() or any(out.iterdir())):
        parser.error('输出目录必须为空')
    out.mkdir(parents=True, exist_ok=True)
    report = {'inputs_present': True, 'simulation_performed': False,
              'commit_requested': args.commit, 'inputs': {name: str(path) for name, path in inputs.items()},
              'bank_bytes': args.bank_bytes, 'bank_count': args.bank_count,
              'cache_bytes': args.cache_bytes, 'pe_count': args.pe_count}
    (out / 'preparation.json').write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps(report), flush=True)
    if args.prepare_only:
        return 0
    support = ROOT / 'verif/performance/support/gemmini_comparison'
    sys.path.insert(0, str(support))
    spec = importlib.util.spec_from_file_location('performance_support', support / 'run_final_performance.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    def source_snapshot():
        def git(*arguments):
            return subprocess.check_output(['git', '-C', str(repo), *arguments])
        commit = git('rev-parse', 'HEAD').decode().strip()
        if commit != args.commit:
            raise ValueError('当前 HEAD 与指定提交不一致')
        names = [name for name in git('ls-files', '-z').decode().split('\0') if name]
        hashes = {name: hashlib.sha256((repo / name).read_bytes()).hexdigest()
                  for name in names if (repo / name).is_file()}
        return {'source_commit': commit, 'source_root': str(repo), 'sha256': hashes,
                'sparse_unavailable': [name for name in names if not (repo / name).is_file()],
                'tracked_status': git('status', '--porcelain=v1', '--untracked-files=no').decode(),
                'staged_diff': git('diff', '--cached', '--binary').decode(errors='surrogateescape'),
                'unstaged_diff': git('diff', '--binary').decode(errors='surrogateescape')}
    before = source_snapshot()
    (out / 'source_snapshot.json').write_text(json.dumps(before, indent=2) + '\n')
    if args.capacity:
        module.save_capacity(args.capacity.resolve(), out, before)
    expected_profile = out / 'expected_hardware_profile.json'
    expected_profile.write_text(json.dumps(module.expected_hardware_profile(
        repo, args.bank_bytes, args.bank_count, args.cache_bytes, args.pe_count), indent=2) + '\n')
    env = tool_environment(out)
    operator = ROOT / 'verif/performance/operators/run.py'
    def execute(command, log):
        with log.open('x') as stream:
            result = subprocess.run([str(x) for x in command], cwd=out, env=env,
                                    stdout=stream, stderr=subprocess.STDOUT)
        if result.returncode:
            raise RuntimeError('执行失败：' + str(log))
    stages = [('operators', inputs['workloads'], 36, 1),
              ('supplementary', inputs['supplementary_workloads'], 26, 1),
              ('exact_ar2', inputs['exact_workloads'], 6, 2)]
    records = []
    build_inputs = {}
    for name, workloads, count, interval in stages:
        stage = out / 'stages' / name
        command = [sys.executable, '-B', operator, '--repo', repo, '--reference-root', inputs['reference_root'],
                   '--workloads', workloads, '--out', stage, '--verilator', args.verilator, '--jobs', '1',
                   '--bank-bytes', str(args.bank_bytes), '--bank-count', str(args.bank_count),
                   '--cache-bytes', str(args.cache_bytes), '--pe-count', str(args.pe_count),
                   '--synthesis', '--fpga', '--ar-min-interval', str(interval),
                   '--plusarg', 'CONV_FRONTEND_PROFILE']
        execute(command, out / (name + '_run.log'))
        run = stage / 'results'
        result = json.loads((run / 'summary.json').read_text())
        if result.get('passed') is not True or result.get('case_count') != count:
            raise ValueError('任务集合不完整：' + name)
        for component in ('sim', 'planner'):
            record_build_inputs(run, component, name, build_inputs)
        compare = out / 'comparison' / name
        if name == 'operators':
            checks = [([sys.executable, support / 'check_public_operators.py',
                        '--run', run, '--out', compare, '--require-leading-gemm', '--public-replay',
                        inputs['public_replay'], '--npu-profile', expected_profile], 'public'),
                      ([sys.executable, support / 'check_repository_operators.py', '--repo', repo, '--run', run,
                        '--old-fast', inputs['old_fast'].parent / 'operators', '--old-default',
                        inputs['old_default'].parent / 'operators', '--reference', inputs['regression_reference'],
                        '--case-count', '36', '--out', compare], 'repository'),
                      ([sys.executable, support / 'check_public_replay_outputs.py', '--run', run,
                        '--replay', inputs['public_replay'], '--out', compare], 'outputs')]
        elif name == 'supplementary':
            checks = [([sys.executable, support / 'check_repository_operators.py', '--repo', repo, '--run', run,
                        '--old-fast', inputs['old_fast'], '--old-default', inputs['old_default'],
                        '--reference', inputs['regression_reference'], '--out', compare], 'repository')]
        else:
            checks = [([sys.executable, support / 'check_exact_operators.py', '--repo', repo, '--run', run,
                        '--public', inputs['public_replay'] / 'nvdla/results.json', '--old-fast',
                        inputs['old_fast'].parent / 'exact_ar2', '--old-default',
                        inputs['old_default'].parent / 'exact_ar2', '--reference', inputs['regression_reference'],
                        '--out', compare], 'exact')]
        for check, label in checks:
            execute(check, out / (name + '_' + label + '.log'))
        binary = run / 'sim/obj/Vtb_latest_operators'
        checksum = hashlib.sha256(binary.read_bytes()).hexdigest()
        records.append({'stage': name, 'cases': count, 'result': str(run), 'binary_sha256': checksum,
                        'command': [str(x) for x in command]})
    if source_snapshot() != before:
        raise ValueError('测量期间源码发生变化')
    if any(not Path(path).is_file() or hashlib.sha256(Path(path).read_bytes()).hexdigest() != checksum
           for path, checksum in build_inputs.items()):
        raise ValueError('测量期间构建输入发生变化')
    execution = {'passed': True, 'source_commit': args.commit, 'source_root': str(repo),
                 'tracked_changes_present': bool(before['tracked_status']),
                 'source_snapshot': str(out / 'source_snapshot.json'),
                 'build_input_sha256': build_inputs, 'independent_builds': True, 'stages': records}
    (out / 'execution.json').write_text(json.dumps(execution, indent=2) + '\n')
    print(json.dumps(execution), flush=True)
    return 0


if __name__ == '__main__':
    sys.exit(main())
