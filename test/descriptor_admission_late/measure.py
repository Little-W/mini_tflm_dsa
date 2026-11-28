#!/usr/bin/env python3
"""测量描述符接收和提交资格的全部寄存器间路径。"""
from __future__ import annotations
import argparse
import hashlib
import json
from pathlib import Path
import runpy
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
FIELDS = ['i_static_ready', 'i_idle_context', 'i_saved_output', 'i_response_output',
          'i_early_output', 'i_row_last', 'i_chunk_end', 'i_prepared_valid', 'i_error',
          'i_fast', 'i_configure', 'i_success', 'i_failure']


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    cases, hashes = {}, {}
    for registered in (0, 1):
        for reference in (True, False):
            name = f'reg{registered}_' + ('reference' if reference else 'current')
            module = 'conv_descriptor_response_admission' + ('_reference' if reference else '')
            source = out / (name + '.sv')
            source.write_text("""// 描述符接收资格的全部独立输入和公开输出均寄存。
module admission_measure(
 input logic i_clk, // 输入与结果的采样时钟
 input logic [15:0] i_value, // 全部独立控制条件
 output logic [1:0] o_result // 描述符接收与提交结果
);
logic [15:0] value_q;
logic [1:0] result;
always_ff @(posedge i_clk) begin value_q<=i_value;o_result<=result;end
""" + f'{module} #(.p_register_descriptor({registered})) u_admission(\n' +
                ',\n'.join(f'.{field}(value_q[{index}])' for index, field in enumerate(FIELDS)) +
                ',\n.i_commit_context(value_q[15:13]),.o_ready(result[0]),.o_commit(result[1]));\nendmodule\n')
            sources = [source, ROOT / ('test/descriptor_admission_late/reference.sv' if reference else
                                      'rtl/npu/conv/conv_descriptor_response_admission.sv')]
            hashes.update({str(path): digest(path) for path in sources})
            cases[name] = dict(top='admission_measure', parameters={},
                configuration='完整十六位独立输入和两个公开结果寄存',
                options=['-D', 'SYNTHESIS=1', '-D', 'XILINX_FPGA=1'], sources=list(map(str, sources)))
    config = out / 'cases.json'
    config.write_text(json.dumps(cases, ensure_ascii=False, indent=2) + '\n')
    sys.path.insert(0, str(ROOT / 'scripts/fpga'))
    paths = runpy.run_path(str(ROOT / 'scripts/fpga/netlist_metrics.py'))['connected_paths']
    results = {}
    for name in cases:
        commands = [
            [sys.executable, ROOT / 'scripts/fpga/open_fpga_synth.py', '--case-config', config,
             '--cases', name, '--out', out / 'pre', '--through', 'pre_lut'],
            [sys.executable, ROOT / 'scripts/fpga/remap_fpga_luts.py', '--source', out / 'pre' / name,
             '--out', out / name, '--mode', 'physical-cost', '--delay-target-ps', '6667',
             '--wire-delay-ps', '300', '--max-lut-inputs', '8', '--discard-abc9-temporaries']]
        for stage, command in enumerate(commands):
            with (out / f'{name}_{stage}.log').open('w') as stream:
                subprocess.run(list(map(str, command)), cwd=ROOT, stdout=stream,
                               stderr=subprocess.STDOUT, check=True)
        metrics = json.loads((out / name / 'metrics.json').read_text())
        verification = json.loads((out / name / 'verification.json').read_text())
        if not metrics['paths']['graph_complete'] or not verification['passed']:
            raise RuntimeError('完整连接图或映射功能检查未完成')
        module = json.loads((out / name / 'mapped.json').read_text())['modules']['admission_measure']
        bits = module['netnames']['value_q']['bits']
        inputs = {}
        for index, field in enumerate(FIELDS + ['i_commit_context[0]', 'i_commit_context[1]', 'i_commit_context[2]']):
            result = paths(module, root_filter=lambda _, cell, port, bit=bits[index]:
                           bit in cell['connections'].get(port, []))
            inputs[field] = result['longest_register_path_cells']
        results[name] = dict(resources=metrics['resources'], paths=metrics['paths'],
                            input_to_output_depth=inputs, mapping_functionally_verified=True)
        print(name, metrics['resources']['logic_lut_cells'],
              metrics['paths']['longest_register_path_cells'], flush=True)
    if any(digest(Path(path)) != expected for path, expected in hashes.items()):
        raise RuntimeError('测量期间源码发生变化')
    summary = dict(passed=True, source_sha256=hashes, cases=results,
                   mapping=dict(mode='physical-cost', delay_target_ps=6667, wire_delay_ps=300,
                                max_lut_inputs=8))
    (out / 'summary.json').write_text(json.dumps(summary, ensure_ascii=False, indent=2) + '\n')


if __name__ == '__main__':
    main()
