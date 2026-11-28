#!/usr/bin/env python3
"""测量完整预取模块的坐标有效位，并检查全部输入和横坐标起点。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT/'scripts/fpga'))
from netlist_metrics import connected_paths, register_origins


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source-root', type=Path, default=ROOT)
    parser.add_argument('--reference', default='c08d2404')
    parser.add_argument('--validation', type=Path, required=True)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--report-only', action='store_true')
    args = parser.parse_args()
    source, out = args.source_root.resolve(), args.out.resolve()
    if not args.report_only:
        subprocess.run([sys.executable, ROOT/'test/frontend_address_arithmetic/measure.py',
                        '--source-root', source, '--reference', args.reference,
                        '--validation', args.validation.resolve(), '--out', out,
                        '--cases', 'prefetch'], cwd=source, check=True)
    complete = json.loads((out/'measurement.json').read_text())
    for name, expected in complete['source_sha256']['current'].items():
        if hashlib.sha256((source/name).read_bytes()).hexdigest() != expected:
            raise ValueError('当前源码与完整预取测量输入不同：'+name)
    report = dict(reference_commit=complete['reference_commit'],
                  source_sha256=complete['source_sha256'], external_input_constraints=[], cases={})
    for key in ('prefetch_reference', 'prefetch_current'):
        folder = out/'mapped'/key
        module = json.loads((folder/'mapped.json').read_text())['modules']['measure']
        for cell, origin in register_origins(out/'pre'/key/'pre_lut.il', 'measure').items():
            if cell in module['cells']:
                module['cells'][cell].setdefault('attributes', {})['fpga_register_origin'] = origin
        def destination(name, cell, port):
            return 'coordinate_valid_q' in cell.get('attributes', {}).get('fpga_register_origin', '')
        def coordinate(name, cell, port):
            return 'accepted_coordinate_q[0]' in cell.get('attributes', {}).get('fpga_register_origin', '')
        all_inputs = connected_paths(module, limit=8, group_limit=8, sink_filter=destination)
        x_inputs = connected_paths(module, limit=8, group_limit=8, root_filter=coordinate,
                                   sink_filter=destination)
        recorded = complete['cases'][key]
        if not all_inputs['graph_complete'] or not x_inputs['graph_complete'] or \
                not recorded['mapped_functional_verification']['passed']:
            raise ValueError('完整连接图或映射功能检查没有完成')
        report['cases'][key] = dict(resources=recorded['resources'],
            complete_module_depth=recorded['complete_paths']['longest_register_path_cells'],
            complete_graph_verified=recorded['complete_paths']['graph_complete'],
            coordinate_valid_paths=all_inputs, accepted_x_paths=x_inputs,
            mapped_sha256=recorded['mapped_sha256'],
            mapped_functional_verification=recorded['mapped_functional_verification'])
        print(key, recorded['resources']['logic_lut_cells'],
              all_inputs['longest_register_path_cells'], x_inputs['longest_register_path_cells'], flush=True)
    (out/'coordinate_measurement.json').write_text(json.dumps(report, ensure_ascii=False, indent=2)+'\n')


if __name__ == '__main__':
    main()
