#!/usr/bin/env python3
"""核对单项提前读取的源码散列，汇总状态证明、协议、数值与映射结果。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def read(path):
    return json.loads(Path(path).read_text())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reports', type=Path, required=True)
    parser.add_argument('--numeric-reference', type=Path, required=True)
    parser.add_argument('--performance-reference', type=Path, required=True)
    parser.add_argument('--original-performance', type=Path, required=True)
    parser.add_argument('--out', type=Path, default=HERE / 'validation.json')
    args = parser.parse_args()
    reports = args.reports.resolve()
    source_hashes, report_hashes = {}, {}

    def load(name):
        path = reports / name
        result = read(path)
        report_hashes[name] = digest(path)
        if 'passed' in result:
            assert result['passed'], name
        for filename, expected in result.get('source_sha256', {}).items():
            path = Path(filename)
            path = path if path.is_absolute() else ROOT / path
            if path.is_relative_to(ROOT):
                relative = str(path.relative_to(ROOT))
                assert digest(path) == expected, relative
                assert source_hashes.get(relative, expected) == expected, relative
                source_hashes[relative] = expected
        return result

    state = load('state/summary.json')
    assert state['reset_proved'] and not state['input_constraints']
    assert state['four_state_samples'] == 4 ** 10
    scope = load('scope/summary.json')
    assert not scope['assumptions']
    assert (scope['proved_exclusions'], scope['proved_operation_modes'],
            scope['reachable_future_sources']) == (12, 2, 6)
    compatibility = load('compatibility/summary.json')
    assert len(compatibility['formal']) == 16
    assert len(compatibility['four_state']) == 24
    assert all(row['passed'] for row in compatibility['formal'] + compatibility['four_state'])
    protocol = load('protocol/summary.json')
    assert sum(len(row['scenarios']) for row in protocol['cases']) == 12
    mapping = load('mapping/summary.json')
    assert all(row['graph_complete'] and row['all_inputs_and_state_to_register_depth'] <= 10
               for row in mapping['cases'])
    window = load('window_dma/summary.json')
    assert window['fpga'] and window['maximum_response_intervals'] == {
        'single_beat': 1, 'within_descriptor': 3, 'descriptor_boundary': 3}
    assert any(line.startswith('WINDOW_DMA_PASS ') for line in window['tests'])

    numerical = []
    for lanes in (8, 16):
        current = load(f'numeric{lanes}/rtl_status.json')
        reference_path = args.numeric_reference / f'numeric{lanes}/rtl_status.json'
        reference = read(reference_path)
        assert current['status'] == reference['status'] == 'PASS'
        keys = ('size', 'lanes', 'bus_width', 'cache_sets', 'cache_ways', 'line_bytes',
                'cache_response_depth', 'register_descriptor', 'target', 'vector_sha256')
        assert all(current[key] == reference[key] for key in keys)
        current_log, reference_log = Path(current['log']), Path(reference['log'])
        actual, expected = current_log.read_text(), reference_log.read_text()
        configurations = int(re.search(r'FRONTEND_CONFIG_PROFILE count=(\d+)', actual)[1])
        jobs, cycles = map(int, re.search(r'RTL_FRONTEND_PASS jobs=(\d+) cycles=(\d+)', actual).groups())
        reference_cycles = int(re.search(r'RTL_FRONTEND_PASS jobs=\d+ cycles=(\d+)', expected)[1])
        assert (jobs, configurations) == (42, 1024)
        assert 'Verilator 5.054' in actual
        numerical.append(dict(passed=True, jobs=jobs, configurations=configurations,
            cycles=cycles, reference_cycles=reference_cycles,
            parameters={key: current[key] for key in keys},
            log_sha256=digest(current_log), reference_log_sha256=digest(reference_log),
            reference_status_sha256=digest(reference_path)))

    operators = load('operators/conv/summary.json')
    build = load('operators/sim/build.json')
    assert build['returncode'] == 0 and build['sources_unchanged_during_build']
    assert build['binary_sha256'] == operators['binary_sha256']
    assert operators['profile']['vector_pe_count'] == 16
    assert operators['profile']['im2col_cache_bytes'] == 65536
    assert operators['profile']['conv_cache_demand_outstanding'] == 2
    old_path = args.performance_reference / 'records/operators/conv/summary.json'
    original_path = args.original_performance / 'records/operators/conv/summary.json'
    old_report, original_report = read(old_path), read(original_path)
    old = {case['name']: case for case in old_report['cases']}
    original = {case['name']: case for case in original_report['cases']}
    workloads = []
    for case in operators['cases']:
        before, uploaded = old[case['name']], original[case['name']]
        assert case['passed'] and before['passed'] and uploaded['passed']
        for expected in (before, uploaded):
            assert case['observed_output_sha256'] == expected['observed_output_sha256']
            assert case['input_tensor_sha256'] == expected['input_tensor_sha256']
        workloads.append(dict(name=case['name'], passed=True,
            cycles=case['measurement']['cycles'], reference_cycles=before['measurement']['cycles'],
            original_cycles=uploaded['measurement']['cycles'],
            output_sha256=case['observed_output_sha256'],
            input_tensor_sha256=case['input_tensor_sha256']))

    c17 = load('c17/summary.json')
    c17_name = 'numeric_depthwise_11x13_c17_o17_s1_p1'
    old_c17_path = args.performance_reference / 'records/supplementary/conv/summary.json'
    original_c17_path = args.original_performance / 'records/supplementary/conv/summary.json'
    old_c17 = next(case for case in read(old_c17_path)['cases'] if case['name'] == c17_name)
    original_c17 = next(case for case in read(original_c17_path)['cases'] if case['name'] == c17_name)
    assert c17['binary_sha256'] == build['binary_sha256']
    assert c17['output_sha256'] == c17['reference_output_sha256']
    assert c17['output_sha256'] == old_c17['observed_output_sha256']
    assert c17['output_sha256'] == original_c17['observed_output_sha256']
    cycles = int(re.search(r'COMMON_OPERATOR_PASS .*?cycles=(\d+)', '\n'.join(c17['profiles']))[1])
    workloads.append(dict(name=c17_name, passed=True, cycles=cycles,
        reference_cycles=old_c17['measurement']['cycles'],
        original_cycles=original_c17['measurement']['cycles'],
        output_sha256=c17['output_sha256'], output_bytes=c17['output_bytes']))

    report = dict(passed=True,
        design='在 WAIT_WORD 运行语义下，复用已有请求寄存器保存同一运行项的下一次读取',
        source_identity='source_sha256 标识本报告验证的完整源码；构建前的提交号仅标识继承来源',
        simulator='Verilator 5.054', source_sha256=dict(sorted(source_hashes.items())),
        proof=dict(reset=True, induction='unbounded', input_constraints=[],
            helper_four_state_samples=state['four_state_samples'],
            production_exclusions=scope['proved_exclusions'],
            production_operation_modes=scope['proved_operation_modes'],
            reachable_future_sources=scope['reachable_future_sources'],
            disabled_full_module_formal_cases=len(compatibility['formal']),
            disabled_full_module_four_state_cases=len(compatibility['four_state']),
            disabled_full_module_four_state_samples=sum(row['checks'] for row in compatibility['four_state'])),
        protocol_cases=12, numerical=numerical, operator_cases=workloads,
        operator_profile=operators['profile'], operator_binary_sha256=operators['binary_sha256'],
        reference_performance_commit=old_report['source_commit'],
        original_performance_commit=original_report['source_commit'],
        reference_reports_sha256={str(path): digest(path) for path in
            (old_path, original_path, old_c17_path, original_c17_path)},
        window_dma={key: window[key] for key in ('maximum_response_intervals',
            'executable_sha256', 'resident_stream_sha256', 'tests')},
        mapping=[{key: row[key] for key in ('parameters', 'resources',
            'longest_register_path_cells', 'all_inputs_and_state_to_register_depth',
            'graph_complete', 'mapped_sha256')} for row in mapping['cases']],
        timing_scope='完整请求流水级；前端和全 SoC 的连接图另行测量',
        report_sha256=report_hashes)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
    print(json.dumps(dict(passed=True, numerical_cycles=[row['cycles'] for row in numerical],
                         workloads=[(row['name'], row['cycles']) for row in workloads]), ensure_ascii=False))


if __name__ == '__main__':
    main()
