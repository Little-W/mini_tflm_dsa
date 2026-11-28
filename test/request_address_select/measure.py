#!/usr/bin/env python3
"""使用真实输入和输出寄存器测量请求地址选择的全部路径。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import runpy
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts/fpga'))
from netlist_metrics import connected_paths


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def execute(command, log):
    with log.open('w') as stream:
        subprocess.run(list(map(str, command)), cwd=ROOT, stdout=stream,
                       stderr=subprocess.STDOUT, check=True)


def inspect(folder):
    mapped = folder / 'mapped.json'
    module = json.loads(mapped.read_text())['modules']['measurement']
    selected = {}
    for name in ('selection_q', 'data_q'):
        bits = module['netnames'][name]['bits']
        roots = set(bits[:1 if name == 'selection_q' else 32])
        report = connected_paths(module, limit=8, group_limit=8,
            root_filter=lambda name, cell, pin: bool(roots.intersection(cell['connections'].get(pin, []))))
        assert report['graph_complete'] and not report['combinational_cycle_nodes']
        selected[name] = report['longest_register_path_cells']
        (folder / (name + '_paths.json')).write_text(json.dumps(report, indent=2) + '\n')
    metrics = json.loads((folder / 'metrics.json').read_text())
    assert metrics['paths']['graph_complete'] and not metrics['paths']['combinational_cycle_nodes']
    return dict(resources=metrics['resources'], graph_complete=True,
        longest_register_path_cells=metrics['paths']['longest_register_path_cells'],
        descriptor_select_depth=selected['selection_q'], descriptor_data_depth=selected['data_q'],
        mapped_sha256=digest(mapped), metrics_sha256=digest(folder / 'metrics.json'))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    resolve = runpy.run_path(str(ROOT / 'scripts/rtl/source_files.py'))['with_dependencies']
    cases, hashes = {}, {}
    for label in ('reference', 'current'):
        module = 'conv_group_range_select' if label == 'reference' else 'conv_request_address_select'
        parameters = '.p_choices(5),.p_width(32)' if label == 'reference' else '.p_width(32)'
        source = out / (label + '.sv')
        source.write_text(f'''module measurement(
 input logic i_clk, // 输入和完整结果的采样时钟
 input logic [4:0] i_select, // 五个相互独立的选择条件
 input logic [4:0][31:0] i_data, // 五个完整地址候选
 output logic [31:0] o_data // 保存后的完整地址
);
logic [4:0] selection_q;
logic [4:0][31:0] data_q;
wire [31:0] result;
always_ff @(posedge i_clk)begin selection_q<=i_select;data_q<=i_data;o_data<=result;end
{module} #({parameters}) u_select(.i_select(selection_q),.i_data(data_q),.o_data(result));
endmodule
''')
        sources = resolve([source], ROOT)
        hashes.update({str(path.relative_to(ROOT)): digest(path) for path in sources if path.is_relative_to(ROOT)})
        cases[label] = dict(top='measurement', parameters={}, sources=list(map(str, sources)),
            options=['-D', 'SYNTHESIS=1', '-D', 'XILINX_FPGA=1'],
            configuration='全部输入及完整地址结果均保存到真实寄存器')
    config = out / 'cases.json'
    config.write_text(json.dumps(cases, ensure_ascii=False, indent=2) + '\n')
    rows = {}
    for label in cases:
        execute([sys.executable, ROOT / 'scripts/fpga/open_fpga_synth.py', '--case-config', config,
            '--cases', label, '--out', out / 'pre', '--through', 'pre_lut'], out / (label + '_pre.log'))
        mapped = out / (label + '_mapped')
        execute([sys.executable, ROOT / 'scripts/fpga/remap_fpga_luts.py', '--source', out / 'pre' / label,
            '--out', mapped, '--mode', 'physical-cost', '--delay-target-ps', '6667',
            '--wire-delay-ps', '300', '--max-lut-inputs', '8', '--discard-abc9-temporaries'],
            out / (label + '_map.log'))
        rows[label] = inspect(mapped)
        print(label, json.dumps(rows[label]), flush=True)
    if any(digest(ROOT / name) != expected for name, expected in hashes.items()):
        raise RuntimeError('映射期间源码发生变化')
    report = dict(passed=True, source_sha256=hashes, cases=rows,
                  scope='包含全部输入与输出寄存器的完整连接图')
    (out / 'summary.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')


if __name__ == '__main__':
    main()
