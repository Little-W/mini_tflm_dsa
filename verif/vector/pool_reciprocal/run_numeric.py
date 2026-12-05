#!/usr/bin/env python3
"""通过标准向量用例在上升沿比较历史参考与候选的全部公开输出。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
SOURCE = Path('rtl/npu/conv/vector/vector_engine.sv')
REFERENCE_SOURCES = (Path('rtl/npu/conv/vector_engine.sv'), SOURCE)
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory, tool_environment


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def save_json(path, data):
    with path.open('x', encoding='utf-8') as stream:
        stream.write(json.dumps(data, ensure_ascii=False, indent=2) + '\n')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--reference', default='e03a7421')
    parser.add_argument('--verilator', default='verilator-modern')
    parser.add_argument('--bus-width', type=int, choices=(32, 64), default=64)
    parser.add_argument('--source-root', type=Path, default=ROOT,
                        help='包含候选RTL的只读源码目录')
    args = parser.parse_args()
    try:
        output_root = resolve_build_directory(args.out)
    except ValueError as error:
        parser.error(str(error))
    source_root = args.source_root.resolve()
    candidate = source_root / SOURCE
    if not candidate.is_file():
        parser.error(f'候选源码不存在：{candidate}')
    executable = shutil.which(args.verilator)
    if executable is None:
        parser.error(f'找不到Verilator：{args.verilator}')
    executable = str(Path(executable).resolve())
    output_root.mkdir(parents=True, exist_ok=True)
    out = resolve_build_directory(tempfile.mkdtemp(prefix='run-', dir=output_root))
    env = tool_environment(out)
    print(f'输出目录：{out}', flush=True)

    git = ['git', '-C', str(ROOT)]
    revision = subprocess.check_output([*git, 'rev-parse', args.reference + '^{commit}'],
                                       cwd=out, env=env, text=True).strip()
    original = None
    reference_source = None
    for path in REFERENCE_SOURCES:
        result = subprocess.run([*git, 'show', revision + ':' + path.as_posix()],
                                cwd=out, env=env, capture_output=True)
        if result.returncode == 0:
            original, reference_source = result.stdout, path
            break
    if original is None:
        raise RuntimeError(f'参考提交中没有可用的向量引擎源文件：{revision}')
    reference_dir = resolve_build_directory(out / 'reference')
    reference_dir.mkdir()
    reference = reference_dir / 'vector_engine.sv'
    with reference.open('xb') as stream:
        stream.write(original)
    reference_sha = digest(reference)
    save_json(reference_dir / 'manifest.json', {
        'revision': revision, 'repository_path': reference_source.as_posix(),
        'saved_source': str(reference), 'sha256': reference_sha,
    })

    runner = ROOT / 'verif/vector/engine/run.py'
    helper = ROOT / 'verif/vector/engine/compare_reference.py'
    top = ROOT / 'verif/vector/engine/vector_engine_dma_top.sv'
    inputs = {str(path): digest(path) for path in (candidate, runner, helper, top, Path(__file__).resolve(), reference)}
    numeric_root = resolve_build_directory(out / 'numeric')
    numeric_root.mkdir()
    command = [sys.executable, str(runner), '--source-root', str(source_root),
               '--reference-engine', str(reference), '--reference-phase', 'posedge',
               '--out', str(numeric_root), '--verilator', executable,
               '--bus-width', str(args.bus_width), '--pes', '8', '--jobs', '1', '--xilinx']
    with (out / 'run.log').open('x') as stream:
        subprocess.run(command, cwd=out, env=env, stdout=stream, stderr=subprocess.STDOUT, check=True)
    summaries = list(numeric_root.glob('run-*/summary.json'))
    if len(summaries) != 1:
        raise RuntimeError('标准向量用例必须生成唯一的独立运行摘要')
    numeric_path = resolve_build_directory(summaries[0])
    if not numeric_path.is_relative_to(numeric_root):
        raise RuntimeError('向量用例摘要超出本次运行目录')
    numeric = json.loads(numeric_path.read_text())
    comparison = numeric.get('cycle_comparison', {})
    outputs = comparison.get('compared_outputs', [])
    if (comparison.get('comparison_phase') != 'posedge' or comparison.get('reset_condition') != 'rst_n'
            or not outputs or len(outputs) != comparison.get('compared_output_ports')):
        raise RuntimeError('缺少上升沿复位过滤及全部公开输出的比较记录')
    runs = numeric.get('runs', [])
    if not runs or not all(item.get('passed') is True for item in runs):
        raise RuntimeError('向量数值用例没有全部通过')
    for item in runs:
        checked = item.get('cycle_comparison', {})
        if (checked.get('passed') is not True or checked.get('cycles', 0) <= 0
                or checked.get('output_ports') != len(outputs)):
            raise RuntimeError('逐周期比较记录不完整')
    if inputs != {path: digest(Path(path)) for path in inputs}:
        raise RuntimeError('比较期间候选源码、参考源码或测试入口发生变化')
    compiled_reference = resolve_build_directory(numeric_path.parent / 'vector_engine_reference.sv')
    if not compiled_reference.is_relative_to(numeric_path.parent):
        raise RuntimeError('编译参考源码超出标准用例运行目录')
    summary = {'passed': True,
               'output_directory': str(out), 'numeric_summary': str(numeric_path),
               'numeric_summary_sha256': digest(numeric_path),
               'source_root': str(source_root), 'command': command,
               'reference_revision': revision, 'reference_repository_path': reference_source.as_posix(),
               'reference_source': str(reference), 'reference_original_sha256': reference_sha,
               'reference_engine_sha256': digest(compiled_reference),
               'comparison_phase': 'posedge', 'reset_condition': 'rst_n',
               'public_outputs_compared': outputs, 'forwarded_parameters': comparison.get('forwarded_parameters', []),
               'all_outputs_checked_each_clock': True,
               'bus_width': args.bus_width, 'numeric': runs,
               'input_sha256': inputs,
               'source_sha256': {str(SOURCE): digest(candidate),
                                  str(Path(__file__).resolve().relative_to(ROOT)): digest(Path(__file__).resolve())},
               'comparison_top_sha256': inputs[str(top)]}
    save_json(out / 'summary.json', summary)
    print(json.dumps({'passed': summary['passed'], 'public_output_ports': len(outputs),
                      'totals': [item['totals'] for item in numeric['runs']]}), flush=True)


if __name__ == '__main__':
    main()
