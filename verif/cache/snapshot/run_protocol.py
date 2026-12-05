#!/usr/bin/env python3
"""顺序执行既有缓存协议测试并保留每组报告与可执行文件。"""
import argparse
import hashlib
import json
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def current_output(stdout, expected, resolve):
    lines = [line.removeprefix('OUTPUT_DIRECTORY ') for line in stdout.splitlines()
             if line.startswith('OUTPUT_DIRECTORY ')]
    if len(lines) != 1 or not Path(lines[0]).is_absolute():
        raise RuntimeError('缓存测试未报告唯一的本次输出目录')
    actual = resolve(lines[0])
    if actual != expected or not actual.is_dir():
        raise RuntimeError('缓存测试输出目录与本次请求不一致')
    return actual


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--verilator', default='verilator-modern')
    parser.add_argument('--profiles', nargs='+', default=['4:2', '2:2', '4:1', '1:2'])
    args = parser.parse_args()
    paths = runpy.run_path(str(ROOT / 'veri/sim/build_paths.py'))
    try:
        base = paths['resolve_build_directory'](args.out)
    except ValueError as error:
        parser.error(str(error))
    base.mkdir(parents=True, exist_ok=True)
    out = paths['resolve_build_directory'](tempfile.mkdtemp(prefix='run-', dir=base))
    env = paths['tool_environment'](out)
    env['MAKEFLAGS'] = 'OPT_FAST=-O1 OPT_SLOW=-O0 VK_PCH_I_FAST= VK_PCH_I_SLOW= CFG_CXXFLAGS_PCH=-E'
    print('OUTPUT_DIRECTORY', out, flush=True)
    reports = []
    for index, profile in enumerate(args.profiles):
        depth, ways = map(int, profile.split(':'))
        folder = out / f'{index:02d}_demand{depth}_ways{ways}'
        if folder.exists():
            raise RuntimeError('缓存测试输出目录已存在')
        command = [sys.executable, str(ROOT / 'verif/cache/pipeline/run.py'), '--out', str(folder),
                   '--verilator', args.verilator, '--jobs', '1', '--profiles', profile]
        run = subprocess.run(command, cwd=out, env=env, text=True, capture_output=True)
        (out / f'profile_{index:02d}.log').write_text(run.stdout + run.stderr)
        if run.returncode:
            raise RuntimeError(f'缓存测试执行失败：{out / f"profile_{index:02d}.log"}')
        actual = current_output(run.stdout, folder, paths['resolve_build_directory'])
        summary = actual / 'summary.json'
        result = json.loads(summary.read_text())
        if result.get('passed') is not True or len(result.get('profiles', [])) != 1:
            raise RuntimeError('Incomplete cache protocol verification')
        checked = result['profiles'][0]
        if (checked.get('passed') is not True or checked.get('depth') != depth or
                checked.get('ways') != ways or len(checked.get('cases', [])) != 12):
            raise RuntimeError('缓存测试配置或场景数量不符')
        log = actual / f'd{depth}_w{ways}' / 'run.log'
        text = log.read_text()
        if (sum(line.startswith('CACHE_PIPELINE_CASE ') for line in text.splitlines()) != 12 or
                sum(line.startswith('CACHE_PIPELINE_PASS ') for line in text.splitlines()) != 1):
            raise RuntimeError('缓存测试日志不完整')
        binary = actual / f'd{depth}_w{ways}/obj/Vtb_cache_pipeline'
        if digest(binary) != checked.get('binary_sha256'):
            raise RuntimeError('缓存测试可执行文件摘要不符')
        source_hashes = result.get('source_sha256')
        if not isinstance(source_hashes, dict) or not source_hashes:
            raise RuntimeError('缓存测试缺少源码摘要')
        for name, value in source_hashes.items():
            source = Path(name).resolve()
            if not source.is_relative_to(ROOT) or not source.is_file() or digest(source) != value:
                raise RuntimeError(f'缓存测试源码摘要不符：{name}')
        reports.append({'profile': profile, 'passed': True, 'report': result,
                        'output_directory': str(actual), 'report_sha256': digest(summary)})
    (out / 'summary.json').write_text(json.dumps({'passed': True, 'makeflags': env['MAKEFLAGS'],
                                                'profiles': reports}, indent=2) + '\n')


if __name__ == '__main__':
    main()
