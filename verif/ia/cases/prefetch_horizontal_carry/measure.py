#!/usr/bin/env python3
"""测量完整预取模块及进入横向低半字进位寄存器的全部路径。"""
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
    parser.add_argument('--reference', default='e4df8a2c')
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
            raise ValueError('当前源码与完整预取映射输入不同：'+name)
    report = dict(reference_commit=complete['reference_commit'],
                  source_sha256=complete['source_sha256'],
                  existing_prefetch_stages_unchanged=True, external_input_constraints=[], cases={})
    for key in ('prefetch_reference', 'prefetch_current'):
        folder = out/'mapped'/key
        module = json.loads((folder/'mapped.json').read_text())['modules']['measure']
        for cell, origin in register_origins(out/'pre'/key/'pre_lut.il', 'measure').items():
            if cell in module['cells']:
                module['cells'][cell].setdefault('attributes', {})['fpga_register_origin'] = origin
        selected = connected_paths(module, limit=8, group_limit=8,
            sink_filter=lambda name, cell, port:
                'prefetch_horizontal_low_carry_q' in cell.get('attributes', {}).get('fpga_register_origin', ''))
        recorded = complete['cases'][key]
        if not selected['graph_complete'] or not recorded['mapped_functional_verification']['passed']:
            raise ValueError('完整路径或技术映射功能检查没有完成')
        report['cases'][key] = dict(resources=recorded['resources'],
            complete_module_depth=recorded['complete_paths']['longest_register_path_cells'],
            complete_graph_verified=recorded['complete_paths']['graph_complete'],
            horizontal_carry_paths=selected, mapped_sha256=recorded['mapped_sha256'],
            mapped_functional_verification=recorded['mapped_functional_verification'])
        print(key, recorded['resources']['logic_lut_cells'], selected['longest_register_path_cells'], flush=True)
    (out/'horizontal_measurement.json').write_text(json.dumps(report, ensure_ascii=False, indent=2)+'\n')


if __name__ == '__main__':
    main()
