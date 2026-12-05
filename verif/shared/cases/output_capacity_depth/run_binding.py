#!/usr/bin/env python3
"""核对两种容量的真实父模块连接，并展开全部相关总线与精度配置。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re
import runpy
import subprocess

ROOT = Path(__file__).resolve().parents[2]
helpers = runpy.run_path(str(ROOT/'test/fifo_s16_pressure/run_binding.py'))
tokens, instance, connections, remove_once = (helpers[name] for name in
                                              ('tokens', 'instance', 'connections', 'remove_once'))


def replace_checked(text, reference, module, name, changes, parameters=()):
    old, new = instance(reference, module), instance(text, module)
    old_ports, new_ports = connections(old, name), connections(new, name)
    for port, expected_old, expected_new in changes:
        if old_ports.pop(port, None) != expected_old or new_ports.pop(port, None) != expected_new:
            raise ValueError('端口连接与完整证明关系不同：'+module+'.'+port)
    if old_ports != new_ports:
        raise ValueError('模块其余端口发生变化：'+module)
    old_parameters = old[:old.index(name)]
    new_parameters = new[:new.index(name)]
    for parameter in parameters:
        new_parameters = new_parameters.replace(parameter, '', 1)
    if tokens(old_parameters) != tokens(new_parameters):
        raise ValueError('模块其余参数发生变化：'+module)
    return text.replace(new, old, 1)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--source-root', type=Path, default=ROOT)
    parser.add_argument('--reference', default='a4ffcef4')
    parser.add_argument('--verilator', default='verilator')
    args = parser.parse_args()
    source, out = args.source_root.resolve(), args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    revision = subprocess.check_output(['git', 'rev-parse', args.reference+'^{commit}'], cwd=source, text=True).strip()
    names = ('rtl/npu/top/npu_matrix_engine.sv', 'rtl/npu/top/npu_output_pipeline.sv')
    current = {name: (source/name).read_text() for name in names}
    reference = {name: subprocess.check_output(['git', 'show', revision+':'+name], cwd=source, text=True) for name in names}

    matrix = current[names[0]]
    matrix = replace_checked(matrix, reference[names[0]], 'npu_controller', 'u_npu_controller',
                             [('o_ia_issue_prepared', None, 'controller_issue_prepared')])
    matrix = replace_checked(matrix, reference[names[0]], 'npu_bias_address_zero', 'u_bias_zero',
                             [('i_issue_eligible', 'controller_issue_eligible', 'controller_issue_prepared'),
                              ('i_output_blocked', None, 'fifo_issue_blocked')],
                             (",\n        .p_late_output_capacity(1'b1)",))
    matrix = replace_checked(matrix, reference[names[0]], 'npu_output_pipeline', 'u_output_pipeline',
                             [('o_fifo_issue_blocked', None, 'fifo_issue_blocked')])
    matrix = remove_once(matrix, r'^\s*logic controller_issue_prepared;[^\n]*\n')
    matrix = remove_once(matrix, r'^\s*logic \[1:0\] fifo_issue_blocked;[^\n]*\n')
    if tokens(matrix) != tokens(reference[names[0]]):
        raise ValueError('矩阵引擎的其余功能表达式发生变化')

    output = current[names[1]]
    output = replace_checked(output, reference[names[1]], 'vec_s16_to_fifo', 'u_vec_s16_to_fifo',
                             [('i_other_full', 'fifo_s8_full_flag', "1'b0"),
                              ('o_issue_full', 'o_fifo_issue_full_flag', 'fifo_s16_issue_full')])
    start = output.index('    assign o_fifo_full_flag =')
    end = output.index('    assign o_direct_final_stream', start)
    old_start = reference[names[1]].index('    assign o_fifo_full_flag =')
    old_end = reference[names[1]].index('    assign o_direct_final_stream', old_start)
    # 此完整组合段另由二态任意输入及四态穷举验证。
    capacity_sha256 = hashlib.sha256(output[start:end].encode()).hexdigest()
    output = output[:start] + reference[names[1]][old_start:old_end] + output[end:]
    output = remove_once(output, r'^\s*output logic \[1:0\] o_fifo_issue_blocked,[^\n]*\n')
    if output.count("assign fifo_s16_issue_full = 1'b0;") != 1:
        raise ValueError('八位专用配置的十六位容量必须为零')
    output = output.replace("assign fifo_s16_issue_full = 1'b0;",
                            'assign o_fifo_issue_full_flag = o_fifo_full_flag && i_output_pending;', 1)
    if tokens(output) != tokens(reference[names[1]]):
        raise ValueError('输出处理模块的其余功能表达式发生变化')

    resolve = runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies']
    sources = resolve([source/names[0]], source)
    hashes = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in
              [*sources, Path(__file__), ROOT/'test/fifo_s16_pressure/run_binding.py']}
    profiles = []
    for label, options in (('bus32', ['-Gp_bus_width=32']), ('bus64', ['-Gp_bus_width=64']),
                           ('int8_bus64', ['-Gp_bus_width=64', '-DGEMMORA_INT8_PROFILE=1'])):
        command = [args.verilator, '--lint-only', '--timing', '-Wno-fatal', '--top-module',
                   'npu_matrix_engine', '-I'+str(source/'include'), '-DGEMMORA_PS_POOL_BYTES=12288',
                   *options, *map(str, sources)]
        with (out/(label+'.log')).open('w') as log:
            result = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT, timeout=600)
        if result.returncode:
            raise RuntimeError('实际矩阵引擎展开失败：'+label)
        profiles.append(dict(profile=label, passed=True, command=command))
    if hashes != {path: hashlib.sha256(Path(path).read_bytes()).hexdigest() for path in hashes}:
        raise RuntimeError('展开期间输入源码发生变化')
    report = dict(passed=True, reference_commit=revision, source_sha256=hashes,
                  parent_functional_tokens_unchanged=True, capacity_connections_verified=True,
                  capacity_source_sha256=capacity_sha256, profiles=profiles)
    (out/'summary.json').write_text(json.dumps(report, ensure_ascii=False, indent=2)+'\n')
    print('OUTPUT_CAPACITY_BINDING_PASS profiles=3')


if __name__ == '__main__':
    main()
