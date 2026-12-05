#!/usr/bin/env python3
"""汇总固定源码的完整控制、四态、实际 NPU 和两种 FIFO 的连接测量。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import runpy
import sys

from prepare_measure import ROOT, CHANGED


def read(path):
    return json.loads(path.read_text())


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reports', type=Path, required=True)
    parser.add_argument('--out', type=Path, default=Path(__file__).resolve().parent)
    args = parser.parse_args()
    reports, out = args.reports.resolve(), args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    sys.path.insert(0, str(ROOT/'scripts/fpga'))
    import netlist_metrics as metrics
    tokens = runpy.run_path(str(ROOT/'test/fifo_s16_pressure/run_binding.py'))['tokens']
    for relative in CHANGED:
        snapshot = reports/'mapping/candidate'/Path(relative).name
        if tokens(snapshot.read_text()) != tokens((ROOT/relative).read_text()):
            raise ValueError('映射输入的完整功能表达式与生产源码不同：'+relative)
    measurement = dict(configuration=dict(matrix_size=16, bus_width=64, s8_fifo_banks=32,
                        s16_fifo_banks=4, shared_bank_bytes=8192, shared_bank_count=7,
                        complete_registered_external_ports=True), results={})
    for label in ('reference', 'candidate'):
        folder = reports/'mapping/mapped'/label
        recorded = read(folder/'metrics.json')
        verification = read(folder/'verification.json')
        if not verification['passed'] or not recorded['paths']['graph_complete']:
            raise ValueError('技术映射或完整连接检查没有完成：'+label)
        module = read(folder/'mapped.json')['modules']['measure']
        for name, origin in metrics.register_origins(reports/'mapping/pre'/label/'pre_lut.il').items():
            if name in module['cells']:
                module['cells'][name].setdefault('attributes', {})['fpga_register_origin'] = origin
        groups = {}
        selections = [(prefix, prefix, None) for prefix in
                      ('u_s8.', 'u_s16.', 'bias_address_q', 'u_controller.')]
        selections += [('s8_to_shared_ram', 'u_s8.', 'u_ram.'),
                       ('s16_to_shared_ram', 'u_s16.', 'u_ram.')]
        for key, prefix, destination in selections:
            def selected(name, cell, port, wanted=prefix):
                return wanted in cell.get('attributes', {}).get('fpga_register_origin', '')
            def endpoint(name, cell, port, wanted=destination):
                return wanted is None or wanted in name or wanted in cell.get('attributes', {}).get('fpga_register_origin', '')
            paths = metrics.connected_paths(module, limit=1, group_limit=1,
                                            root_filter=selected, sink_filter=endpoint)
            groups[key] = dict(longest_register_path_cells=paths['longest_register_path_cells'],
                               graph_complete=paths['graph_complete'],
                               critical_path=paths['register_to_register_paths'])
        measurement['results'][label] = dict(resources=recorded['resources'],
            longest_register_path_cells=recorded['paths']['longest_register_path_cells'],
            graph_complete=recorded['paths']['graph_complete'],
            functional_mapping_verified=verification['passed'], selected_origins=groups,
            mapped_sha256=digest(folder/'mapped.json'), metric_sha256=digest(folder/'metrics.json'))
    (out/'measurement.json').write_text(json.dumps(measurement, ensure_ascii=False, indent=2)+'\n')

    control = read(reports/'control/summary.json')
    combinational = read(reports/'combinational/summary.json')
    binding = read(reports/'public_binding/summary.json')
    execution = read(reports/'npu/execution/summary.json')
    build = read(reports/'npu/sim/build.json')
    if not all(item['passed'] for item in (control, combinational, binding, execution)):
        raise ValueError('有检查没有通过')
    for collection in (control['source_sha256'], combinational['source_sha256'], binding['source_sha256']):
        for name, expected in collection.items():
            path = Path(name)
            if path.is_relative_to(ROOT) and digest(path) != expected:
                raise ValueError('正式检查后的输入源码发生变化：'+name)
    source_hashes = {name: digest(ROOT/name) for name in
        (*CHANGED, 'rtl/npu/top/npu_matrix_engine.sv', 'rtl/npu/top/npu_output_pipeline.sv')}
    for name, expected in source_hashes.items():
        if build['source_sha256'].get(name) != expected:
            raise ValueError('实际 NPU 使用的生产源码不同：'+name)
    validation = dict(passed=True, reference_commit=control['reference_commit'],
        source_sha256=source_hashes, external_input_assumptions=[],
        complete_control=dict(profiles=len(control['results']), complete_public_outputs=True,
                              complete_common_register_state=True,
                              register_widths=sorted({item['register_width'] for item in control['results']})),
        combinational=dict(formal_profiles=sum(item['formal_profiles'] for item in combinational['results']),
                           widths=combinational['widths'], modes=combinational['results']),
        parent_binding=dict(profiles=[item['profile'] for item in binding['profiles']],
                            parent_functional_tokens_unchanged=binding['parent_functional_tokens_unchanged']),
        actual_npu=dict(cases=execution['cases'], completed_cases=execution['completed_cases'],
                        int32_checks=execution['int32_checks'], coverage=execution['coverage'],
                        measurements=execution['suite']['measurements'],
                        binary_sha256=build['binary_sha256'], source_sha256=build['source_sha256'],
                        source_unchanged_during_build=build['sources_unchanged_during_build']),
        report_sha256={name: digest(reports/name) for name in
            ('control/summary.json', 'combinational/summary.json', 'public_binding/summary.json',
             'npu/execution/summary.json', 'npu/sim/build.json')})
    (out/'validation.json').write_text(json.dumps(validation, ensure_ascii=False, indent=2)+'\n')
    print(json.dumps({name: dict(lut=item['resources']['logic_lut_cells'],
                                maximum=item['longest_register_path_cells'],
                                selected={key: value['longest_register_path_cells']
                                          for key, value in item['selected_origins'].items()})
                      for name, item in measurement['results'].items()}, ensure_ascii=False))
    print('OUTPUT_CAPACITY_VALIDATION_PASS')


if __name__ == '__main__':
    main()
