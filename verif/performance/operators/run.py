#!/usr/bin/env python3
"""在独立构建目录中准备并执行共同算子测试。"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repo', type=Path, required=True)
    parser.add_argument('--reference-root', type=Path, required=True)
    parser.add_argument('--workloads', type=Path, required=True)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--jobs', type=int, default=2)
    parser.add_argument('--verilator', default='verilator')
    parser.add_argument('--bank-bytes', type=int, choices=(2048, 4096, 8192), default=4096)
    parser.add_argument('--bank-count', type=int, choices=(6, 7, 8, 9), default=8)
    parser.add_argument('--cache-bytes', type=int, default=4096)
    parser.add_argument('--pe-count', type=int, choices=(8, 16), default=8)
    parser.add_argument('--cases', nargs='+')
    parser.add_argument('--synthesis', action='store_true')
    parser.add_argument('--fpga', action='store_true')
    parser.add_argument('--prepare-only', action='store_true')
    parser.add_argument('--skip-build', action='store_true')
    parser.add_argument('--ar-min-interval', type=int, default=1)
    parser.add_argument('--plusarg', action='append', default=[])
    args = parser.parse_args()
    if args.skip_build:
        parser.error('此入口不支持复用构建')
    if args.jobs < 1 or args.ar_min_interval < 1 or args.fpga and not args.synthesis:
        parser.error('并行数或综合配置无效')
    repo, reference, workloads = (path.resolve() for path in (args.repo, args.reference_root, args.workloads))
    if repo != ROOT:
        parser.error('此入口仅支持当前工程源码目录')
    out = resolve_build_directory(args.out)
    inputs = [reference, workloads] + ([repo] if repo != ROOT else [])
    if out == (ROOT / 'build').resolve() or any(out.is_relative_to(p) or p.is_relative_to(out) for p in inputs):
        parser.error('输出目录必须与输入目录分离')
    if out.exists() and (not out.is_dir() or any(out.iterdir())):
        parser.error('输出目录必须为空')
    support = repo / 'verif/performance/support/gemmini_comparison'
    runner = support / 'run_storage_operators.py'
    required = [runner, support / 'run_mini.py',
                support / 'run_mini_conv.py',
                repo / 'verif/ps/support/ps_compression/planner_profile.py',
                reference / 'scripts/memory_service/axi_memory.sv',
                reference / 'scripts/memory_service/source_manifest.json',
                workloads / 'gemm/workloads.json', workloads / 'conv/workloads.json']
    missing = [str(path) for path in required if not path.is_file()]
    if missing:
        parser.error('缺少输入文件：' + ', '.join(missing))
    if not any((repo / path).is_file() for path in ('verif/conv/npu/run.py', 'test/conv_npu/run.py')):
        parser.error('被测仓库缺少 NPU 测试入口：' + str(repo))
    out.mkdir(parents=True, exist_ok=True)
    env = tool_environment(out)
    command = [sys.executable, '-B', str(runner), '--repo', str(repo), '--reference-root', str(reference),
               '--workloads', str(workloads), '--out', str(out / 'results'),
               '--jobs', str(args.jobs), '--bank-bytes', str(args.bank_bytes), '--bank-count', str(args.bank_count),
               '--cache-bytes', str(args.cache_bytes), '--pe-count', str(args.pe_count),
               '--verilator', args.verilator, '--ar-min-interval', str(args.ar_min_interval)]
    if args.prepare_only:
        command.append('--prepare-only')
    for value in args.plusarg:
        command += ['--plusarg', value]
    if args.cases:
        command += ['--cases', *args.cases]
    if args.synthesis:
        command.append('--synthesis')
    if args.fpga:
        command.append('--fpga')
    runner_hash = hashlib.sha256(runner.read_bytes()).hexdigest()
    with (out / 'run.log').open('x') as log:
        result = subprocess.run(command, cwd=out, env=env, stdout=log, stderr=subprocess.STDOUT)
    summary = out / 'results/summary.json'
    passed = result.returncode == 0 and (args.prepare_only or
              (summary.is_file() and json.loads(summary.read_text()).get('passed') is True))
    passed = passed and hashlib.sha256(runner.read_bytes()).hexdigest() == runner_hash
    report = {'passed': passed, 'simulation_performed': not args.prepare_only,
              'returncode': result.returncode, 'command': command, 'runner': str(runner),
              'runner_sha256': runner_hash, 'source_root': str(repo)}
    (out / 'execution.json').write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps(report), flush=True)
    return 0 if passed else 1


if __name__ == '__main__':
    sys.exit(main())
