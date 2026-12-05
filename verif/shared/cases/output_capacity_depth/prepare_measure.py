#!/usr/bin/env python3
"""连接实际两种输出 FIFO、控制器、偏置选择与共享 RAM，准备容量反馈测量。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
CHANGED = ('rtl/npu/control/npu_controller.sv',
           'rtl/npu/control/npu_ia_issue_select.sv',
           'rtl/npu/top/bias/npu_bias_address_zero.sv',
           'rtl/npu/top/bias/npu_bias_issue_select.sv')


def complete_wrapper(source, candidate):
    text = (source/'test/fifo_s16_pressure/connected_measure.sv').read_text()
    fifo = (source/'rtl/npu/writeback/vec_s8_to_fifo.sv').read_text()
    header = fifo[fifo.index('module vec_s8_to_fifo'):fifo.index('\n);')]
    header = re.sub(r'/\*.*?\*/|//[^\n]*', ' ', header, flags=re.S)
    ports = re.findall(r'^\s*(input|output)\s+(?:(?:wire|logic|reg|signed)\s+)*(\[[^]]+\])?\s*(\w+)', header, re.M)
    declarations, signals, updates, connections = [], [], [], []
    for direction, width, port in ports:
        if port in ('clk', 'rst_n'):
            connections.append(f'.{port}({port})')
            continue
        if port == 'fifo_full_flag':
            connections.append('.fifo_full_flag(s8_full)')
            continue
        declarations.append(f'{direction} logic {width} s8_{port}, // 八位输出 FIFO 的 {port} 公开信号。')
        signals.append(f'logic {width} s8_{port}_q;')
        connections.append(f'.{port}(s8_{port}_q)')
        updates.append(f's8_{port}_q<=s8_{port};' if direction == 'input' else f's8_{port}<=s8_{port}_q;')
    if len(ports) != 21:
        raise ValueError('八位 FIFO 公开端口解析不完整')
    text = text.replace('input logic  s16_in_valid,', '\n'.join(declarations)+'\ninput logic  s16_in_valid,', 1)
    text = text.replace('logic [31:0] bias_address_q,', '\n'.join(signals)+'\nlogic s8_full;\nlogic [31:0] bias_address_q,', 1)
    text = text.replace('always_ff @(posedge clk) begin\n', 'always_ff @(posedge clk) begin\n'+'\n'.join(updates)+'\n', 1)
    text = re.sub(r'^input logic\s+c_fifo_full_flag[^\n]*\n', '', text, flags=re.M)
    text = re.sub(r'^logic\s+fifo_full_flag_q;\n', '', text, flags=re.M)
    text = text.replace('fifo_full_flag_q<=c_fifo_full_flag;\n', '')
    text = text.replace('fifo_full_flag_q', 's8_full')
    instance = '''vec_s8_to_fifo #(.VLEN(VLEN),.BANKS(32),.BUS_WIDTH(BUS_WIDTH),
 .ENABLE_TRANSPOSE(1),.p_cyclic_storage(1'b1),.p_precomputed_watermark(1'b1)) u_s8(
'''+',\n'.join(connections)+'\n);\n'
    text = text.replace('endmodule\n', instance+'endmodule\n', 1)
    if candidate:
        text = text.replace('logic s16_mode_q, s16_full, s16_issue_full;',
                            'logic s16_mode_q, s16_full, s16_issue_full;\n'
                            'logic issue_prepared, full_selected, combined_full;\nlogic [1:0] output_blocked;')
        text = text.replace('.fifo_full_flag(s16_issue_full)', '.fifo_full_flag(combined_full)')
        text = text.replace('.o_ia_issue_eligible(issue_eligible)',
                            '.o_ia_issue_eligible(issue_eligible),.o_ia_issue_prepared(issue_prepared)')
        text = text.replace('npu_bias_address_zero #(.p_width(32))',
                            "npu_bias_address_zero #(.p_width(32),.p_late_output_capacity(1'b1))")
        text = text.replace('.i_issue_eligible(issue_eligible)',
                            '.i_issue_eligible(issue_prepared),.i_output_blocked(output_blocked)')
        text = text.replace('.i_other_full(s8_full)', ".i_other_full(1'b0)")
        pipeline = (source/'rtl/npu/top/npu_output_pipeline.sv').read_text()
        start = pipeline.index('    assign o_fifo_full_flag =')
        end = pipeline.index('    assign o_direct_final_stream', start)
        capacity = pipeline[start:end].replace('    logic fifo_s16_issue_full;\n', '')
        names = {'i_run_16x8': 's16_mode_q', 'i_output_pending': 'output_conditions_q[2]',
                 'fifo_s8_full_flag': 's8_full', 'fifo_s16_full_flag': 's16_full',
                 'fifo_s16_issue_full': 's16_issue_full', 'o_fifo_full_flag': 'full_selected',
                 'o_fifo_issue_full_flag': 'combined_full', 'o_fifo_issue_blocked': 'output_blocked'}
        pattern = re.compile(r'\b('+'|'.join(names)+r')\b')
        capacity = pattern.sub(lambda match: names[match[0]], capacity)
        text = text.replace('endmodule\n', capacity+'endmodule\n', 1)
    return text


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source-root', type=Path, default=ROOT)
    parser.add_argument('--reference', default='a4ffcef4')
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    source = args.source_root.resolve()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    reference = subprocess.check_output(['git', 'rev-parse', args.reference+'^{commit}'], cwd=source, text=True).strip()
    cases = {}
    for label in ('reference', 'candidate'):
        folder = out/label
        folder.mkdir(exist_ok=True)
        wrapper = folder/'measure.sv'
        wrapper.write_text(complete_wrapper(source, label == 'candidate'))
        sources = [wrapper]
        for relative in CHANGED:
            path = folder/Path(relative).name
            path.write_bytes(subprocess.check_output(['git', 'show', reference+':'+relative.replace('/top/bias/', '/top/')], cwd=source)
                             if label == 'reference' else (source/relative).read_bytes())
            sources.append(path)
        cases[label] = dict(top='measure', sources=list(map(str, sources)),
                           options=['-DSYNTHESIS=1', '-DXILINX_FPGA=1'],
                           configuration='真实 S8/S16 FIFO、控制器、偏置、部分和及共享 RAM')
    (out/'cases.json').write_text(json.dumps(cases, ensure_ascii=False, indent=2)+'\n')
    hashes = {name: hashlib.sha256((source/name).read_bytes()).hexdigest() for name in CHANGED}
    hashes['rtl/npu/top/npu_output_pipeline.sv'] = hashlib.sha256(
        (source/'rtl/npu/top/npu_output_pipeline.sv').read_bytes()).hexdigest()
    (out/'prepared.json').write_text(json.dumps(dict(reference_commit=reference, source_sha256=hashes), indent=2)+'\n')


if __name__ == '__main__':
    main()
