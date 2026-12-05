#!/usr/bin/env python3
"""运行 FPGA 映射与资源分类检查。"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment

CASES = ('direct_connections', 'function_resources')
FUNCTION_RESULT = 'FUNCTION_ATTRIBUTION_TEST_PASS lut_cells=6 shared=1 unique=3 unobserved=1 unclassified=1'


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def source_hashes(source_root):
    paths = [Path(__file__).resolve(), HERE / 'test_direct_connections.py',
             HERE / 'test_function_resources.py', ROOT / 'veri/sim/build_paths.py']
    for directory, patterns in ((source_root / 'rtl', ('*.sv', '*.v', '*.svh', '*.vh')),
                                (source_root / 'include', ('*.svh', '*.vh')),
                                (ROOT / 'scripts/fpga', ('*.py',)),
                                (ROOT / 'scripts/rtl', ('*.py',))):
        if directory.is_dir():
            for pattern in patterns:
                paths.extend(directory.rglob(pattern))
    return {str(path.resolve()): digest(path) for path in sorted(set(paths)) if path.is_file()}


def run_command(command, folder, environment, timeout):
    log_path = folder / 'runner.log'
    with log_path.open('w') as log:
        process = subprocess.Popen(command, cwd=folder, env=environment, stdout=log,
                                   stderr=subprocess.STDOUT, start_new_session=True)
        try:
            code = process.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            process.wait()
            return None, log_path
    return code, log_path


def check_direct(folder, output):
    matches = list((folder / 'artifacts').glob('run-*/summary.json'))
    if len(matches) != 1:
        raise ValueError('未找到唯一的直接连接检查摘要')
    path = matches[0]
    report = json.loads(path.read_text())
    stages = report.get('stages', [])
    bits = report.get('compared_output_bits')
    if (report.get('passed') is not True or report.get('unmapped_internal_logic_cells') != 0
            or not isinstance(bits, int) or isinstance(bits, bool) or bits <= 0
            or [item.get('name') for item in stages] != ['prepare', 'map', 'equivalence']
            or any(item.get('passed') is not True for item in stages)):
        raise ValueError('直接连接检查摘要不完整')
    markers = re.findall(r'^DIRECT_CONNECTION_TEST_PASS output_bits=(\d+)$', output, re.M)
    if markers != [str(bits)]:
        raise ValueError('直接连接检查的输出数量与摘要不一致')
    for item in stages:
        for suffix, field in (('.ys', 'script_sha256'), ('.log', 'log_sha256')):
            artifact = path.parent / (item['name'] + suffix)
            if item.get(field) != digest(artifact):
                raise ValueError(f'阶段文件摘要不一致: {artifact.name}')
    hashes = report.get('source_sha256')
    if not isinstance(hashes, dict) or not hashes:
        raise ValueError('缺少直接连接检查的输入摘要')
    for filename, expected in hashes.items():
        if digest(Path(filename)) != expected:
            raise ValueError(f'检查输入已改变: {filename}')
    return {'summary': str(path), 'summary_sha256': digest(path), 'compared_output_bits': bits}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', required=True, type=Path)
    parser.add_argument('--case', choices=CASES, action='append', help='选择一项或多项检查')
    parser.add_argument('--python', default=sys.executable, help='运行检查所用的 Python 可执行文件')
    parser.add_argument('--source-root', type=Path, default=ROOT, help='直接连接检查的 RTL 源码目录')
    parser.add_argument('--timeout', type=int, default=3600, help='每项检查的最长运行秒数')
    args = parser.parse_args()
    if args.timeout <= 0 or args.case and len(set(args.case)) != len(args.case):
        parser.error('超时时间须大于零，检查项不能重复')
    python = shutil.which(args.python)
    if not python:
        parser.error('找不到 Python 可执行文件')
    source_root = args.source_root.resolve()
    if not (source_root / 'rtl').is_dir():
        parser.error('源码目录中缺少 rtl')
    try:
        base = resolve_build_directory(args.out)
        base.mkdir(parents=True, exist_ok=True)
        out = resolve_build_directory(tempfile.mkdtemp(prefix='run-', dir=base))
    except (OSError, ValueError) as error:
        parser.error(str(error))
    print('OUTPUT_DIRECTORY', out, flush=True)
    selected = args.case or CASES
    before = source_hashes(source_root)
    (out / 'sources_before.json').write_text(json.dumps(before, indent=2) + '\n')
    results = []
    for name in selected:
        folder = out / name
        folder.mkdir()
        script = HERE / ('test_' + name + '.py')
        command = [str(Path(python).resolve()), str(script)]
        if name == 'direct_connections':
            command += ['--source-root', str(source_root), '--out', str(folder / 'artifacts')]
        result = {'id': name, 'command': command, 'passed': False}
        try:
            code, log_path = run_command(command, folder, tool_environment(folder), args.timeout)
            result['returncode'] = code
            output = log_path.read_text(errors='replace')
            if code is None:
                result['status'] = 'timeout'
            elif code != 0:
                result['status'] = 'failed'
            else:
                if name == 'direct_connections':
                    result.update(check_direct(folder, output))
                elif output.splitlines().count(FUNCTION_RESULT) != 1:
                    raise ValueError('资源分类检查缺少完整成功结果')
                result.update(status='passed', passed=True)
        except (OSError, ValueError, KeyError, TypeError) as error:
            result.update(status='failed', error=str(error))
        log_path = folder / 'runner.log'
        if log_path.is_file():
            result['log_sha256'] = digest(log_path)
        results.append(result)
    after = source_hashes(source_root)
    (out / 'sources_after.json').write_text(json.dumps(after, indent=2) + '\n')
    changed = sorted(path for path in set(before) | set(after) if before.get(path) != after.get(path))
    summary = {'passed': not changed and len(results) == len(selected) and all(r['passed'] for r in results),
               'source_root': str(source_root), 'source_changes': changed,
               'sources_before_sha256': digest(out / 'sources_before.json'),
               'sources_after_sha256': digest(out / 'sources_after.json'), 'results': results}
    (out / 'summary.json').write_text(json.dumps(summary, ensure_ascii=False, indent=2) + '\n')
    print(json.dumps(summary, ensure_ascii=False), flush=True)
    return 0 if summary['passed'] else 1


if __name__ == '__main__':
    raise SystemExit(main())
