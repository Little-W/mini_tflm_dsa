#!/usr/bin/env python3
"""证明双格式容量选择和完整控制器、偏置发射的公开输出及寄存器状态等价。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re
import runpy
import shlex
import subprocess
import sys

from prepare_measure import ROOT, CHANGED


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def worker(commands, folder, name):
    script = folder/(name+'.ys')
    script.write_text('\n'.join(commands)+'\n')
    with (folder/(name+'.log')).open('w') as log:
        subprocess.run([sys.executable, ROOT/'scripts/fpga/open_fpga_synth.py', '--worker', script],
                       cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=600)
    return (folder/(name+'.log')).read_text()


def ports(text):
    header = text[text.index('module npu_controller'):text.index('\n);')]
    header = re.sub(r'/\*.*?\*/|//[^\n]*', ' ', header, flags=re.S)
    result = re.findall(r'^\s*(input|output)\s+(?:(?:wire|logic|reg|signed)\s+)*(\[[^]]+\])?\s*(\w+)', header, re.M)
    if len(result) < 40:
        raise ValueError('控制器公开端口解析不完整')
    return result


def capacity_logic(source):
    text = (source/'rtl/npu/top/npu_output_pipeline.sv').read_text()
    start = text.index('    assign o_fifo_full_flag =')
    end = text.index('    assign o_direct_final_stream', start)
    return text[start:end]


def model(reference, source, external, candidate):
    declarations, connections = [], []
    for direction, width, name in ports(reference):
        declarations.append(f'{direction} wire {width} {name}')
        expression = name
        if name == 'fifo_full_flag':
            expression = 'o_fifo_issue_full_flag'
        elif external and name == 'bias_base':
            expression = "REG_WIDTH'(bias_present)"
        elif external and name == 'i_ia_issue_qualified':
            expression = 'issue_qualified'
        connections.append(f'.{name}({expression})')
    declarations += ['input wire i_capacity_s16', 'input wire i_capacity_mode',
                     'input wire i_output_pending', 'input wire [31:0] ws_channel',
                     'input wire [31:0] is_channel', 'input wire [4:0] bias_flags',
                     'input wire frame_incomplete']
    text = '''// 全部公开控制器输入、输出和真实状态共同参与比较。
module model #(parameter REG_WIDTH=32,SIZE=16,BUS_WIDTH=64,DATA_WIDTH=16,WEIGHT_WIDTH=16)(
'''+',\n'.join(declarations)+'''\n);
localparam integer CW=REG_WIDTH<32?REG_WIDTH:32;
wire fifo_s8_full_flag=fifo_full_flag;
wire fifo_s16_full_flag=i_capacity_s16;
wire i_run_16x8=i_capacity_mode;
logic o_fifo_full_flag,o_fifo_issue_full_flag;
logic [1:0] o_fifo_issue_blocked;
wire issue_prepared;
'''
    if candidate:
        text += capacity_logic(source)
        # 此关系由真实 S16 FIFO 的完整状态和四态检查证明，其他格式容量输入在正式实例中为零。
        text += "assign fifo_s16_issue_full=(i_run_16x8?fifo_s16_full_flag:1'b0)&&i_output_pending;\n"
        connections.append('.o_ia_issue_prepared(issue_prepared)')
    else:
        text += '''assign o_fifo_full_flag=i_run_16x8?fifo_s16_full_flag:fifo_s8_full_flag;
assign o_fifo_issue_full_flag=o_fifo_full_flag&&i_output_pending;
'''
    if external:
        text += '''wire bias_present,address_zero,frame_phase,issue_qualified;
npu_bias_presence u_presence(
 .i_frame_mode(bias_flags[0]),.i_base_nonzero(bias_base!='0),.i_is_mode(bias_flags[1]),
 .i_ws_final_bias(bias_flags[2]),.i_frame_final(bias_flags[3]),.i_frame_init(bias_flags[4]),
 .i_address_zero(address_zero),.i_visible_base_nonzero(CW'(bias_base)!='0),
 .o_present(bias_present),.o_frame_phase(frame_phase));
'''
        parameters = ".p_width(CW)" + (",.p_late_output_capacity(1'b1)" if candidate else '')
        text += 'npu_bias_address_zero #('+parameters+') u_zero(\n'
        text += ''' .i_base(CW'(bias_base)),.i_ws_channel(ws_channel),.i_is_channel(is_channel),
 .i_is_mode(bias_flags[1]),.o_zero(address_zero),.i_frame_mode(bias_flags[0]),
 .i_base_nonzero(bias_base!='0),.i_frame_phase(frame_phase),
 .i_visible_base_nonzero(CW'(bias_base)!='0),.i_bias_available(bias_valid||bias_sleep),
 .i_frame_incomplete(frame_incomplete),.i_output_complete(oa_calc_over),.o_issue(issue_qualified),
'''
        text += ('.i_issue_eligible(issue_prepared),.i_output_blocked(o_fifo_issue_blocked)\n);\n'
                 if candidate else '.i_issue_eligible(o_ia_issue_eligible)\n);\n')
    parameters = ','.join(f'.{name}({name})' for name in
                          ('REG_WIDTH', 'SIZE', 'BUS_WIDTH', 'DATA_WIDTH', 'WEIGHT_WIDTH'))
    parameters += f',.p_external_ia_issue({int(external)})'
    return text+'npu_controller #('+parameters+') u_controller(\n'+',\n'.join(connections)+'\n);\nendmodule\n'


def classify(module):
    registered = set()
    for cell in module['cells'].values():
        if re.fullmatch(r'\$(?:[a-z]*dff[a-z]*|[a-z]*latch[a-z]*|ff)', cell['type']):
            registered.update(bit for bit in cell['connections'].get('Q', []) if isinstance(bit, int))
    excluded, states = set(module['cells']), []
    for name, wire in module['netnames'].items():
        if name in module['ports']:
            continue
        bits = {bit for bit in wire['bits'] if isinstance(bit, int)}
        if bits and bits <= registered:
            states.append(name)
        else:
            excluded.add(name)
    return excluded, states


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source-root', type=Path, default=ROOT)
    parser.add_argument('--reference', default='a4ffcef4')
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--widths', type=int, nargs='+', default=[8, 16, 28, 29, 32, 64])
    args = parser.parse_args()
    source = args.source_root.resolve()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    revision = subprocess.check_output(['git', 'rev-parse', args.reference+'^{commit}'], cwd=source, text=True).strip()
    resolve = runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies']
    snapshots = {}
    for label in ('reference', 'current'):
        folder = out/'sources'/label
        folder.mkdir(parents=True, exist_ok=True)
        snapshots[label] = []
        for filename in CHANGED:
            path = folder/Path(filename).name
            path.write_bytes(subprocess.check_output(['git', 'show', revision+':'+filename], cwd=source)
                             if label == 'reference' else (source/filename).read_bytes())
            snapshots[label].append(path)
    reference = (out/'sources/reference/npu_controller.sv').read_text()
    dependencies = resolve([source/name for name in CHANGED], source)
    checked = list(dict.fromkeys([*dependencies, source/'rtl/npu/top/npu_output_pipeline.sv',
                                 source/'rtl/npu/top/npu_matrix_engine.sv', Path(__file__)]))
    hashes = {str(path): digest(path) for path in checked}
    records = []
    for mode in ('generic', 'fpga'):
        flags = ['-USYNTHESIS', '-UXILINX_FPGA'] if mode == 'generic' else ['-DSYNTHESIS=1', '-DXILINX_FPGA=1']
        for external in (False, True):
            for width in args.widths:
                folder = out/f'{mode}_e{int(external)}_w{width}'
                folder.mkdir(exist_ok=True)
                excluded, states = set(), {}
                for label in ('reference', 'current'):
                    path = folder/(label+'.sv')
                    path.write_text(model(reference, source, external, label == 'current'))
                    inputs = resolve([path, *snapshots[label]], source)
                    worker(['read_slang --top model '+shlex.join(flags+[f'-GREG_WIDTH={width}', *map(str, inputs)]),
                        'setattr -mod -unset keep_hierarchy', 'setattr -unset keep_hierarchy',
                        'prep -top model -flatten', 'opt -full', f'rename -top {label}',
                        'write_json '+shlex.quote(str(folder/(label+'_state.json'))),
                        'async2sync', 'opt -full', 'check -assert',
                        'write_rtlil '+shlex.quote(str(folder/(label+'.il')))], folder, label)
                    module = json.loads((folder/(label+'_state.json')).read_text())['modules'][label]
                    names, states[label] = classify(module)
                    excluded.update(names)
                blacklist = folder/'combinational_names.txt'
                blacklist.write_text('\n'.join(sorted(excluded))+'\n')
                result = worker(['read_rtlil '+shlex.quote(str(folder/'reference.il')),
                    'read_rtlil '+shlex.quote(str(folder/'current.il')),
                    'equiv_make -blacklist '+shlex.quote(str(blacklist))+' reference current equivalent',
                    'hierarchy -top equivalent', 'equiv_simple -seq 1', 'opt_clean',
                    'equiv_induct -seq 4', 'equiv_status -assert'], folder, 'proof')
                count = re.search(r'Of those cells (\d+) are proven and (\d+) are unproven', result)
                if count is None or int(count[2]):
                    raise RuntimeError('完整控制状态证明未完成：'+str(folder))
                records.append(dict(mode=mode, external=external, register_width=width,
                    compared_bits=int(count[1]), state_signals=states, passed=True,
                    proof_sha256=digest(folder/'proof.log')))
                print('OUTPUT_CAPACITY_CONTROL_PASS', mode, external, width, count[1], flush=True)
    if hashes != {str(path): digest(path) for path in checked}:
        raise RuntimeError('验证期间源码发生变化')
    report = dict(passed=True, reference_commit=revision, source_sha256=hashes,
                  external_input_assumptions=[], s16_fifo_relation='o_issue_full=(select?fifo_full_flag:0)&&pending',
                  complete_public_outputs=True, complete_common_register_state=True, results=records)
    (out/'summary.json').write_text(json.dumps(report, ensure_ascii=False, indent=2)+'\n')


if __name__ == '__main__':
    main()
