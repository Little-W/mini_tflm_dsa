#!/usr/bin/env python3
"""按矩阵引擎的实际连接比较两种容量和偏置状态参与的输入发送结果。"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import runpy
import shlex
import subprocess

from run_control import ROOT, digest, worker

WIDTHS = (1, 2, 3, 8, 16, 28, 29, 32, 40, 64)


def expression(source, instance, port):
    start = re.search(r'\b' + re.escape(instance) + r'\s*\(', source).end()
    match = re.search(r'\.' + re.escape(port) + r'\s*\(', source[start:])
    begin = start + match.end()
    end, depth = begin, 1
    while depth:
        depth += (source[end] == '(') - (source[end] == ')')
        end += 1
    return re.sub(r'\s+', '', source[begin:end - 1])


def model(available, reused):
    return '''// 两种输出格式容量和两个偏置暂停状态独立输入。
module matrix_capacity_model #(parameter REG_WIDTH=32)(
 input wire [REG_WIDTH-1:0] bias_base, // 配置寄存器完整偏置基址
 input wire [31:0] ws_channel, // 权重驻留模式的输出列
 input wire [31:0] is_channel, // 输入驻留模式的输出行
 input wire [15:0] flags, // 数据、状态、偏置、帧和两种容量的独立条件
 output wire expected, // 控制器内部发送选择的结果
 output wire actual, // 矩阵引擎外部发送选择的结果
 output wire equal // 两种实际连接的发送结果一致
);
localparam integer CW=REG_WIDTH<32?REG_WIDTH:32;
wire bias_group_valid=flags[4];
wire bias_load_sleep=flags[5];
wire bias_sleep=flags[6];
wire [1:0] fifo_issue_blocked=flags[15:14];
wire present,address_zero,phase,prepared;
npu_bias_presence u_presence(
 .i_frame_mode(flags[7]),.i_base_nonzero(bias_base!='0),.i_is_mode(flags[8]),
 .i_ws_final_bias(flags[9]),.i_frame_final(flags[10]),.i_frame_init(flags[11]),
 .i_address_zero(address_zero),.i_visible_base_nonzero(CW'(bias_base)!='0),
 .o_present(present),.o_frame_phase(phase));
npu_ia_issue_select u_local(
 .i_ps_ready(flags[0]),.i_data_ready(flags[1]),.i_aux_ready(flags[2]),
 .i_state_ready(flags[3]),.i_output_full(|fifo_issue_blocked),
 .i_output_complete(flags[7]?!flags[12]:flags[13]),
 .i_bias_valid(bias_group_valid),.i_bias_optional(!present),
 .i_bias_reused(REUSED),.o_trigger(expected),.o_eligible(),.o_prepared(prepared));
npu_bias_address_zero #(.p_width(CW),.p_late_output_capacity(1'b1)) u_external(
 .i_base(CW'(bias_base)),.i_ws_channel(ws_channel),.i_is_channel(is_channel),
 .i_is_mode(flags[8]),.o_zero(address_zero),.i_issue_eligible(prepared),
 .i_frame_mode(flags[7]),.i_base_nonzero(bias_base!='0),.i_frame_phase(phase),
 .i_visible_base_nonzero(CW'(bias_base)!='0),.i_bias_available(AVAILABLE),
 .i_frame_incomplete(flags[12]),.i_output_complete(flags[13]),
 .i_output_blocked(fifo_issue_blocked),.o_issue(actual));
assign equal=expected===actual;
endmodule
'''.replace('REUSED', reused).replace('AVAILABLE', available)


def bench():
    lines = ['// 所有实际输入逐位覆盖四态；两种容量和偏置暂停分别变化。',
             'module tb;', 'reg [143:0] stimulus=0,known;',
             'wire [63:0] base=stimulus[143:80];',
             'wire [31:0] ws=stimulus[79:48],is_=stimulus[47:16];',
             'wire [15:0] flags=stimulus[15:0];',
             'integer coverage[144][4];integer checks=0,samples=0;',
             "integer seed=32'h327b1b63,issued=0,blocked=0;",
             'function automatic logic four(input integer value);',
             "case(value)0:four=0;1:four=1;2:four=1'bx;default:four=1'bz;endcase endfunction",
             'task automatic random_binary;',
             "for(integer index=0;index<144;index++)stimulus[index]=1'($random(seed));endtask"]
    for width in WIDTHS:
        lines += [f'wire expected_{width},actual_{width};',
                  f'matrix_capacity_model #(.REG_WIDTH({width})) u{width}(',
                  f'.bias_base(base[{width-1}:0]),.ws_channel(ws),.is_channel(is_),',
                  f'.flags(flags),.expected(expected_{width}),.actual(actual_{width}),.equal());']
    lines += ['task automatic check;begin #1;']
    for width in WIDTHS:
        lines += [f'checks++;if(expected_{width}!==actual_{width})',
                  f'$fatal(1,"MATRIX_CAPACITY width={width} input=%h expected=%b actual=%b",stimulus,expected_{width},actual_{width});']
    lines += ['for(integer index=0;index<144;index++)begin',
              'case(stimulus[index])',
              "1'b0:coverage[index][0]++;1'b1:coverage[index][1]++;",
              "1'bx:coverage[index][2]++;1'bz:coverage[index][3]++;endcase end",
              "if(actual_32===1'b1)issued++;",
              "if((|flags[15:14])===1'b1 && actual_32===1'b0)blocked++;",
              'samples++;end endtask', 'initial begin',
              'if($bits(stimulus)!=144)$fatal(1,"MATRIX_CAPACITY_INPUT_WIDTH");',
              'for(integer index=0;index<144;index++)for(integer symbol=0;symbol<4;symbol++)coverage[index][symbol]=0;',
              '// 地址抵消、帧执行与完整偏置/容量控制的四态组合。',
              'for(integer context_id=0;context_id<8;context_id++)begin',
              'for(integer sample=0;sample<16384;sample++)begin',
              "stimulus={context_id[0]?64'd0:64'd4,context_id[1]?32'hffffffff:32'd0,",
              "context_id[2]?32'hffffffff:32'd0,16'h100f};",
              'stimulus[4]=four((sample>>0)&3);stimulus[5]=four((sample>>2)&3);',
              'stimulus[6]=four((sample>>4)&3);stimulus[14]=four((sample>>6)&3);',
              'stimulus[15]=four((sample>>8)&3);stimulus[7]=four((sample>>10)&3);',
              'stimulus[12]=four((sample>>12)&3);check();end end',
              '// 所有配置和控制字段共同随机变化。',
              'for(integer sample=0;sample<8192;sample++)begin',
              'random_binary();check();end',
              'for(integer context_id=0;context_id<16;context_id++)begin',
              'random_binary();known=stimulus;',
              "if(context_id%2==0)known[143:80]=-64'(known[79:48]<<2);",
              'for(integer index=0;index<144;index++)for(integer symbol=0;symbol<4;symbol++)begin',
              'stimulus=known;stimulus[index]=four(symbol);check();end end',
              'for(integer sample=0;sample<8192;sample++)begin',
              'for(integer index=0;index<144;index++)stimulus[index]=four($random(seed)&3);',
              'check();end',
              'for(integer index=0;index<144;index++)for(integer symbol=0;symbol<4;symbol++)',
              'if(coverage[index][symbol]==0)$fatal(1,"MATRIX_CAPACITY_COVERAGE bit=%0d symbol=%0d",index,symbol);',
              'if(issued==0||blocked==0)$fatal(1,"MATRIX_CAPACITY_EVENTS");',
              '$display("MATRIX_CAPACITY_FOUR_STATE_PASS samples=%0d checks=%0d input_bits=144 symbols=4 issued=%0d blocked=%0d",samples,checks,issued,blocked);',
              '$finish;end endmodule']
    return '\n'.join(lines) + '\n'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    parent = ROOT/'rtl/npu/top/npu_matrix_engine.sv'
    source = parent.read_text()
    available = expression(source, 'u_bias_zero', 'i_bias_available')
    reused = expression(source, 'u_npu_controller', 'bias_sleep')
    required = {
        ('u_npu_controller', 'bias_valid'): 'bias_group_valid',
        ('u_npu_controller', 'o_ia_issue_prepared'): 'controller_issue_prepared',
        ('u_npu_controller', 'fifo_full_flag'): 'fifo_issue_full_flag',
        ('u_bias_zero', 'i_issue_eligible'): 'controller_issue_prepared',
        ('u_bias_zero', 'i_output_blocked'): 'fifo_issue_blocked',
        ('u_output_pipeline', 'o_fifo_issue_blocked'): 'fifo_issue_blocked',
        ('u_output_pipeline', 'o_fifo_issue_full_flag'): 'fifo_issue_full_flag',
    }
    if any(expression(source, instance, port) != value
           for (instance, port), value in required.items()):
        raise ValueError('实际矩阵发送连接需要更新完整输入模型')
    if reused != 'bias_load_sleep' or available != 'bias_group_valid||bias_load_sleep':
        raise ValueError('偏置状态与实际控制器连接需要统一建模')
    instance_parameters = re.search(r'npu_bias_address_zero\s*#\((.*?)\)\s*u_bias_zero', source, re.S)
    if not instance_parameters or ".p_late_output_capacity(1'b1)" not in re.sub(r'\s+', '', instance_parameters[1]):
        raise ValueError('矩阵外部发送必须启用独立容量末级选择')
    design = out/'matrix_capacity.sv'
    design.write_text(model(available, reused))
    tb = out/'tb.sv'
    tb.write_text(bench())
    resolve = runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies']
    inputs = resolve([design], ROOT)
    tracked = [parent, *inputs, Path(__file__), ROOT/'test/output_capacity_depth/run_control.py']
    hashes = {str(path): digest(path) for path in tracked}
    records = []
    for mode in ('generic', 'fpga'):
        defines = [] if mode == 'generic' else ['-DSYNTHESIS=1', '-DXILINX_FPGA=1']
        formal_defines = ['-USYNTHESIS', '-UXILINX_FPGA'] if mode == 'generic' else defines
        for width in WIDTHS:
            log = worker(['read_slang --top matrix_capacity_model ' +
                          shlex.join([*formal_defines, f'-GREG_WIDTH={width}', *map(str, inputs)]),
                          'setattr -mod -unset keep_hierarchy', 'setattr -unset keep_hierarchy',
                          'prep -top matrix_capacity_model -flatten',
                          'sat -verify -prove equal 1 -show-inputs'], out, f'{mode}_{width}')
            if 'SUCCESS!' not in log:
                raise RuntimeError('完整矩阵发送关系证明未完成')
        binary = out/(mode + '.vvp')
        commands = [['iverilog', '-g2012', '-s', 'tb', *defines, '-o', str(binary),
                     *map(str, inputs), str(tb)], ['vvp', str(binary)]]
        for command, label in zip(commands, ('compile', 'four_state')):
            with (out/(mode + '_' + label + '.log')).open('w') as stream:
                subprocess.run(command, stdout=stream, stderr=subprocess.STDOUT, check=True, timeout=600)
        text = (out/(mode + '_four_state.log')).read_text()
        line = re.search(r'^MATRIX_CAPACITY_FOUR_STATE_PASS (.*)$', text, re.M)
        if line is None:
            raise RuntimeError('完整矩阵发送四态比较未完成')
        counts = {key: int(value) for key, value in re.findall(r'(\w+)=(\d+)', line[1])}
        records.append(dict(mode=mode, formal_profiles=len(WIDTHS), passed=True, **counts,
                            log_sha256=digest(out/(mode + '_four_state.log'))))
        print(line[0], flush=True)
    if hashes != {str(path): digest(path) for path in tracked}:
        raise RuntimeError('检查期间矩阵连接或计算模块发生变化')
    result = dict(passed=True, actual_bias_available=available, controller_bias_reused=reused,
                  independent_capacity_bits=2, independent_bias_sleep_inputs=True,
                  external_input_assumptions=[], register_widths=WIDTHS,
                  results=records, source_sha256=hashes)
    (out/'summary.json').write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')


if __name__ == '__main__':
    main()
