#!/usr/bin/env python3
"""验证完整地址位宽、格式容量及偏置末级选择的二态和四态关系。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re
import runpy
import shlex
import subprocess

from run_control import ROOT, capacity_logic, digest, worker

WIDTHS = (1, 2, 3, 8, 16, 28, 29, 32, 40, 64)


def models(source):
    text = '''// 任意地址、通道和控制条件均参与完整公开输出比较。
module bias_model #(parameter WIDTH=32)(
 input wire [WIDTH-1:0] base, // 控制器可见的完整偏置基址。
 input wire [31:0] ws_channel, // 权重驻留输出列。
 input wire [31:0] is_channel, // 输入驻留输出行。
 input wire [8:0] flags, // 九个独立发送及帧控制输入。
 input wire [1:0] blocked, // 两种输出格式的独立容量阻塞。
 output wire [3:0] expected, // 参考默认与末级容量条件的地址、发送结果。
 output wire [3:0] actual, // 生产模块的对应完整结果。
 output wire equal // 两种模式的所有公开输出均一致。
);
'''
    for late in (0, 1):
        for label, module in (('expected', 'reference_npu_bias_address_zero'),
                              ('actual', 'npu_bias_address_zero')):
            parameters = f'.p_width(WIDTH)' + (f',.p_late_output_capacity({late})' if label == 'actual' else '')
            eligible = 'flags[0]' if label == 'actual' or not late else '(flags[0]&&!(|blocked))'
            text += f'''{module} #({parameters}) u_{label}_{late}(
 .i_base(base),.i_ws_channel(ws_channel),.i_is_channel(is_channel),.i_is_mode(flags[8]),
 .i_issue_eligible({eligible}),.i_frame_mode(flags[1]),.i_base_nonzero(flags[2]),
 .i_frame_phase(flags[3]),.i_visible_base_nonzero(flags[4]),.i_bias_available(flags[5]),
 .i_frame_incomplete(flags[6]),.i_output_complete(flags[7]),
 .o_zero({label}[{2*late}]),.o_issue({label}[{2*late+1}])'''
            text += (',.i_output_blocked(blocked)' if label == 'actual' else '') + ');\n'
    text += '''assign equal=actual==expected;
endmodule
// 三个独立候选、任务状态及两种容量输入全部保留。
module select_model(
 input wire [7:0] stimulus, // 完整八位控制输入。
 output wire [1:0] expected, // 默认和末级容量模式的参考输出。
 output wire [1:0] actual, // 两种参数下的生产输出。
 output wire equal // 两种输出均一致。
);
reference_npu_bias_issue_select u_reference(.i_candidates(stimulus[7:5]),
 .i_frame_mode(stimulus[4]),.i_frame_incomplete(stimulus[3]),
 .i_output_complete(stimulus[2]),.o_issue(expected[0]));
assign expected[1]=expected[0]&&!(|stimulus[1:0]);
for(genvar mode=0;mode<2;mode++)begin:g_mode
 npu_bias_issue_select #(.p_late_output_capacity(mode)) u_current(
 .i_candidates(stimulus[7:5]),.i_frame_mode(stimulus[4]),
 .i_frame_incomplete(stimulus[3]),.i_output_complete(stimulus[2]),
 .i_output_blocked(stimulus[1:0]),.o_issue(actual[mode]));
end
assign equal=actual==expected;
endmodule
// 完整输入发送选择器比较公开触发、完整资格及提前准备关系。
module issue_model(
 input wire [8:0] stimulus, // 部分和、输入、辅助、状态、完成、容量及三种偏置条件。
 output wire [2:0] expected, // 参考触发、完整资格及独立准备条件。
 output wire [2:0] actual, // 当前模块对应的三个公开结果。
 output wire equal // 所有公开关系一致。
);
reference_npu_ia_issue_select u_reference(
 .i_ps_ready(stimulus[8]),.i_data_ready(stimulus[7]),.i_aux_ready(stimulus[6]),
 .i_state_ready(stimulus[5]),.i_output_complete(stimulus[4]),.i_output_full(stimulus[3]),
 .i_bias_valid(stimulus[2]),.i_bias_optional(stimulus[1]),.i_bias_reused(stimulus[0]),
 .o_trigger(expected[0]),.o_eligible(expected[1]));
assign expected[2]=stimulus[8]&&stimulus[7]&&stimulus[6]&&stimulus[5];
npu_ia_issue_select u_current(
 .i_ps_ready(stimulus[8]),.i_data_ready(stimulus[7]),.i_aux_ready(stimulus[6]),
 .i_state_ready(stimulus[5]),.i_output_complete(stimulus[4]),.i_output_full(stimulus[3]),
 .i_bias_valid(stimulus[2]),.i_bias_optional(stimulus[1]),.i_bias_reused(stimulus[0]),
 .o_trigger(actual[0]),.o_eligible(actual[1]),.o_prepared(actual[2]));
assign equal=actual==expected;
endmodule
// 容量组合段直接取自真实输出流水线；十六位关系由完整 FIFO 状态检查证明。
module capacity_model #(parameter INT8=0)(
 input wire [3:0] stimulus, // 输出格式、输出需求及两种 FIFO 的容量状态。
 output wire expected, // 公开格式选择与输出需求的参考表达式。
 output wire actual, // 当前生产容量组合段的结果。
 output wire equal // 公开容量信号一致。
);
wire i_run_16x8=stimulus[3],i_output_pending=stimulus[2];
wire fifo_s16_full_flag=INT8?1'b0:stimulus[1],fifo_s8_full_flag=stimulus[0];
logic o_fifo_full_flag,o_fifo_issue_full_flag;
logic [1:0] o_fifo_issue_blocked;
'''
    text += capacity_logic(source)
    text += '''assign fifo_s16_issue_full=INT8?1'b0:
 ((i_run_16x8?fifo_s16_full_flag:1'b0)&&i_output_pending);
assign expected=(i_run_16x8?fifo_s16_full_flag:fifo_s8_full_flag)&&i_output_pending;
assign actual=o_fifo_issue_full_flag;
assign equal=actual==expected;
endmodule
'''
    return text


def bench():
    text = '''// 每个实际输入位均覆盖 0、1、X、Z，并穷举八位末级选择。
module tb;
reg [138:0] stimulus=0;
wire [63:0] base=stimulus[138:75];
wire [31:0] ws_channel=stimulus[74:43],is_channel=stimulus[42:11];
wire [8:0] flags=stimulus[10:2];
wire [1:0] blocked=stimulus[1:0];
reg [7:0] select_stimulus=0;
reg [8:0] issue_stimulus=0;
reg [3:0] capacity_stimulus=0;
wire [1:0] select_expected,select_actual,capacity_expected,capacity_actual;
wire [2:0] issue_expected,issue_actual;
integer coverage[139][4];
integer seed=32'h341ced8, samples=0,checks=0,select_checks=0,capacity_checks=0;
integer issue_checks=0;
integer issue_events=0,blocked_events=0,zero_events=0;
function automatic logic four(input integer value);
 case(value)0:four=0;1:four=1;2:four=1'bx;default:four=1'bz;endcase
endfunction
task automatic random_binary;
 for(integer index=0;index<139;index++)stimulus[index]=1'($random(seed));
endtask
select_model u_select(.stimulus(select_stimulus),.expected(select_expected),.actual(select_actual),.equal());
issue_model u_issue(.stimulus(issue_stimulus),.expected(issue_expected),.actual(issue_actual),.equal());
for(genvar mode=0;mode<2;mode++)begin:g_capacity
 capacity_model #(.INT8(mode)) u_capacity(.stimulus(capacity_stimulus),
  .expected(capacity_expected[mode]),.actual(capacity_actual[mode]),.equal());
end
'''
    for width in WIDTHS:
        text += f'''wire [3:0] expected_{width},actual_{width};
bias_model #(.WIDTH({width})) u_{width}(.base(base[{width-1}:0]),
 .ws_channel(ws_channel),.is_channel(is_channel),.flags(flags),.blocked(blocked),
 .expected(expected_{width}),.actual(actual_{width}),.equal());
'''
    text += 'task automatic check_bias;\n#1;\n'
    for width in WIDTHS:
        text += f'''if(expected_{width}!==actual_{width})
 $fatal(1,"CAPACITY_BIAS width={width} input=%h expected=%b actual=%b",stimulus,expected_{width},actual_{width});
checks+=4;
'''
    text += '''for(integer index=0;index<139;index++)begin
 case(stimulus[index])
  1'b0:coverage[index][0]++;1'b1:coverage[index][1]++;
  1'bx:coverage[index][2]++;1'bz:coverage[index][3]++;
 endcase
end
if(actual_32[3]===1'b1)issue_events++;
if(expected_32[1]===1'b1 && actual_32[3]===1'b0 && (|blocked)===1'b1)blocked_events++;
if(actual_32[0]===1'b1)zero_events++;
samples++;
endtask
initial begin
 if($bits(stimulus)!=139)$fatal(1,"CAPACITY_INPUT_WIDTH");
 for(integer index=0;index<139;index++)for(integer symbol=0;symbol<4;symbol++)coverage[index][symbol]=0;
 for(integer value=0;value<256;value++)begin
  for(integer index=0;index<4;index++)capacity_stimulus[index]=four((value>>(2*index))&3);
  #1;if(capacity_expected!==capacity_actual)$fatal(1,"CAPACITY_FORMAT input=%b",capacity_stimulus);
  capacity_checks+=2;
 end
 for(integer value=0;value<65536;value++)begin
  for(integer index=0;index<8;index++)select_stimulus[index]=four((value>>(2*index))&3);
  #1;if(select_expected!==select_actual)$fatal(1,"CAPACITY_SELECT input=%b",select_stimulus);
  select_checks+=2;
 end
 for(integer value=0;value<262144;value++)begin
  for(integer index=0;index<9;index++)issue_stimulus[index]=four((value>>(2*index))&3);
  #1;if(issue_expected!==issue_actual)$fatal(1,"CAPACITY_IA_SELECT input=%b",issue_stimulus);
  issue_checks+=3;
 end
 for(integer value=0;value<4096;value++)begin
  random_binary();
  if(value%4==0)stimulus[138:75]=-64'(ws_channel<<2);
  if(value%4==1)stimulus[138:75]=-64'(is_channel<<2);
  check_bias();
 end
 for(integer value=0;value<4096;value++)begin
  for(integer index=0;index<139;index++)stimulus[index]=four($random(seed)&3);
  check_bias();
 end
 for(integer value=0;value<4096;value++)begin
  random_binary();stimulus[138:75]=value[0]?64'd4:64'd0;
  stimulus[74:43]=0;stimulus[42:11]=32'hffffffff;
  for(integer index=0;index<6;index++)stimulus[index]=four((value>>(2*index))&3);
  check_bias();
 end
 for(integer index=0;index<139;index++)begin
  for(integer symbol=0;symbol<4;symbol++)begin
   random_binary();stimulus[index]=four(symbol);check_bias();
  end
 end
 for(integer index=0;index<139;index++)for(integer symbol=0;symbol<4;symbol++)
  if(coverage[index][symbol]==0)$fatal(1,"CAPACITY_COVERAGE bit=%0d symbol=%0d",index,symbol);
 if(issue_events==0 || blocked_events==0 || zero_events==0)$fatal(1,"CAPACITY_EVENTS");
 $display("OUTPUT_CAPACITY_FOUR_STATE_PASS samples=%0d checks=%0d select_checks=%0d capacity_checks=%0d issue_checks=%0d input_bits=139 symbols=4 issue=%0d blocked=%0d zero=%0d",
  samples,checks,select_checks,capacity_checks,issue_checks,issue_events,blocked_events,zero_events);
 $finish;
end
endmodule
'''
    return text


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source-root', type=Path, default=ROOT)
    parser.add_argument('--reference', default='a4ffcef4')
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--iverilog', default='iverilog')
    parser.add_argument('--vvp', default='vvp')
    args = parser.parse_args()
    source, out = args.source_root.resolve(), args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    revision = subprocess.check_output(['git', 'rev-parse', args.reference+'^{commit}'], cwd=source, text=True).strip()
    names = ('npu_bias_address_zero', 'npu_bias_issue_select', 'npu_ia_issue_select')
    old = []
    for name in names:
        path = out/('reference_'+name+'.sv')
        directory = 'control' if name == 'npu_ia_issue_select' else 'top'
        text = subprocess.check_output(['git', 'show', revision+':rtl/npu/'+directory+'/'+name+'.sv'], cwd=source, text=True)
        for token in names:
            text = re.sub(r'\b'+token+r'\b', 'reference_'+token, text)
        path.write_text(text)
        old.append(path)
    model = out/'models.sv'
    model.write_text(models(source))
    tb = out/'tb.sv'
    tb.write_text(bench())
    resolve = runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies']
    inputs = resolve([model, *old, source/'rtl/npu/top/bias/npu_bias_address_zero.sv'], source)
    tracked = [*inputs, source/'rtl/npu/top/npu_output_pipeline.sv', Path(__file__), ROOT/'test/output_capacity_depth/run_control.py']
    hashes = {str(path): digest(path) for path in tracked}
    results = []
    for mode in ('generic', 'fpga'):
        flags = ['-USYNTHESIS', '-UXILINX_FPGA'] if mode == 'generic' else ['-DSYNTHESIS=1', '-DXILINX_FPGA=1']
        profiles = [('bias_model', [f'-GWIDTH={width}'], str(width)) for width in WIDTHS]
        profiles += [('select_model', [], 'select'), ('issue_model', [], 'issue'),
                     ('capacity_model', ['-GINT8=0'], 'capacity'),
                     ('capacity_model', ['-GINT8=1'], 'int8_capacity')]
        for top, parameters, label in profiles:
            log = worker(['read_slang --top '+top+' '+shlex.join(flags+parameters+list(map(str, inputs))),
                          'setattr -mod -unset keep_hierarchy', 'setattr -unset keep_hierarchy',
                          'prep -top '+top+' -flatten', 'sat -verify -prove equal 1 -show-inputs'],
                         out, mode+'_'+label)
            if 'SUCCESS!' not in log:
                raise RuntimeError('完整组合关系未通过：'+mode+' '+label)
        binary = out/(mode+'.vvp')
        commands = [[args.iverilog, '-g2012', '-s', 'tb', *(flags if mode == 'fpga' else []),
                     '-o', str(binary), *map(str, inputs), str(tb)], [args.vvp, str(binary)]]
        for command, label in zip(commands, ('compile', 'four_state')):
            with (out/(mode+'_'+label+'.log')).open('w') as log:
                subprocess.run(command, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=600)
        text = (out/(mode+'_four_state.log')).read_text()
        line = re.search(r'^OUTPUT_CAPACITY_FOUR_STATE_PASS (.*)$', text, re.M)
        if line is None:
            raise RuntimeError('四态完整比较没有完成')
        counts = {key: int(value) for key, value in re.findall(r'(\w+)=(\d+)', line[1])}
        results.append(dict(mode=mode, formal_profiles=len(profiles), passed=True, commands=commands,
                            **counts, log_sha256=digest(out/(mode+'_four_state.log'))))
        print(line[0], flush=True)
    if hashes != {str(path): digest(path) for path in tracked}:
        raise RuntimeError('验证期间输入源码发生变化')
    report = dict(passed=True, reference_commit=revision, widths=WIDTHS, source_sha256=hashes,
                  external_input_assumptions=[], results=results)
    (out/'summary.json').write_text(json.dumps(report, ensure_ascii=False, indent=2)+'\n')


if __name__ == '__main__':
    main()
