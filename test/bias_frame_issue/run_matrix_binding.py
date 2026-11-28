#!/usr/bin/env python3
"""按实际矩阵端口连接检查输入发送条件、全部控制器状态及四态传播。"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import shlex
import subprocess

import run as checks

ROOT = Path(__file__).resolve().parents[2]


def expression(source, instance, port):
    start = re.search(r'\b'+re.escape(instance)+r'\s*\(', source).end()
    match = re.search(r'\.'+re.escape(port)+r'\s*\(', source[start:])
    begin = start + match.end()
    end, depth = begin, 1
    while depth:
        depth += (source[end] == '(') - (source[end] == ')')
        end += 1
    return re.sub(r'\s+', '', source[begin:end-1])


def comb_model(available, reused):
    return '''// 偏置状态分别输入，发送条件从真实父模块连接读取。
module matrix_issue_model #(parameter REG_WIDTH=32)(
 input wire [REG_WIDTH-1:0] bias_base,
 input wire [31:0] ws_channel,is_channel,
 input wire [14:0] flags,
 output wire expected,actual,equal
);
localparam integer CW=REG_WIDTH<32?REG_WIDTH:32;
wire bias_group_valid=flags[5];
wire bias_load_sleep=flags[6];
wire bias_sleep=flags[7];
wire present,address_zero,phase,eligible;
npu_bias_presence u_presence(
 .i_frame_mode(flags[8]),.i_base_nonzero(bias_base!='0),.i_is_mode(flags[9]),
 .i_ws_final_bias(flags[10]),.i_frame_final(flags[11]),.i_frame_init(flags[12]),
 .i_address_zero(address_zero),.i_visible_base_nonzero(CW'(bias_base)!='0),
 .o_present(present),.o_frame_phase(phase));
npu_ia_issue_select u_local(
 .i_ps_ready(flags[0]),.i_data_ready(flags[1]),.i_aux_ready(flags[2]),
 .i_state_ready(flags[3]),.i_output_full(flags[4]),
 .i_output_complete(flags[8]?!flags[13]:flags[14]),
 .i_bias_valid(bias_group_valid),.i_bias_optional(!present),
 .i_bias_reused(REUSED),.o_trigger(expected),.o_eligible(eligible));
npu_bias_address_zero #(.p_width(CW)) u_external(
 .i_base(CW'(bias_base)),.i_ws_channel(ws_channel),.i_is_channel(is_channel),
 .i_is_mode(flags[9]),.o_zero(address_zero),.i_issue_eligible(eligible),
 .i_frame_mode(flags[8]),.i_base_nonzero(bias_base!='0),.i_frame_phase(phase),
 .i_visible_base_nonzero(CW'(bias_base)!='0),.i_bias_available(AVAILABLE),
 .i_frame_incomplete(flags[13]),.i_output_complete(flags[14]),.o_issue(actual));
assign equal=expected===actual;
endmodule
'''.replace('REUSED', reused).replace('AVAILABLE', available)


def four_state(out, inputs, available, reused):
    widths = (1, 2, 3, 8, 16, 28, 29, 32, 40, 64)
    model = out/'matrix_issue.sv'
    model.write_text(comb_model(available, reused))
    lines = ['// 十种位宽共享完整输入，各偏置资格保持相互独立。',
             'module tb;', 'reg [63:0] base;reg [31:0] ws,is_;reg [14:0] flags;',
             'reg [142:0] values,known;integer checks=0;integer rng=32\'h714bc3a9;',
             'function automatic [31:0] random_word;',
             'rng=rng^(rng<<13);rng=rng^(rng>>17);rng=rng^(rng<<5);return rng;endfunction',
             'function automatic logic four_value(input integer value);',
             'case(value)0:four_value=0;1:four_value=1;2:four_value=1\'bx;3:four_value=1\'bz;endcase endfunction']
    for width in widths:
        lines += [f'wire e{width},a{width};',
                  f'matrix_issue_model #(.REG_WIDTH({width})) u{width}(',
                  f'.bias_base(base[{width-1}:0]),.ws_channel(ws),.is_channel(is_),',
                  f'.flags(flags),.expected(e{width}),.actual(a{width}),.equal());']
    lines += ['task check;begin #1;']
    for width in widths:
        lines += [f'checks++;if(e{width}!==a{width})$fatal(1,"MATRIX_ISSUE width={width} flags=%b base=%h ws=%h is=%h expected=%b actual=%b",flags,base,ws,is_,e{width},a{width});']
    lines += ['end endtask', 'initial begin',
              '// 全部偏置有效、两类暂停、输出容量、帧完成及模式四态组合。',
              'for(integer context_id=0;context_id<8;context_id++)begin',
              'for(integer sample=0;sample<16384;sample++)begin',
              'base=context_id[0]?64\'d0:64\'d4;ws=context_id[1]?32\'hffffffff:0;',
              'is_=context_id[2]?32\'hffffffff:0;flags=15\'h280f;',
              'flags[5]=four_value((sample>>0)&3);flags[6]=four_value((sample>>2)&3);',
              'flags[7]=four_value((sample>>4)&3);flags[4]=four_value((sample>>6)&3);',
              'flags[8]=four_value((sample>>8)&3);flags[13]=four_value((sample>>10)&3);',
              'flags[14]=four_value((sample>>12)&3);check();end end',
              '// 所有物理输入位分别取0、1、X、Z，并保留地址进位边界。',
              'for(integer context_id=0;context_id<16;context_id++)begin',
              'known={random_word(),random_word(),random_word(),random_word(),15\'(random_word())};',
              'if(context_id%2==0)known[142:79]=-64\'(known[78:47]<<2);',
              'for(integer bit_index=0;bit_index<143;bit_index++)begin',
              'for(integer value=0;value<4;value++)begin',
              'values=known;values[bit_index]=four_value(value);',
              '{base,ws,is_,flags}=values;check();end end end',
              '// 多个数据和控制位同时未知。',
              'for(integer sample=0;sample<32768;sample++)begin',
              'for(integer bit_index=0;bit_index<143;bit_index++)',
              'values[bit_index]=four_value(random_word()%4);',
              '{base,ws,is_,flags}=values;check();end',
              '$display("MATRIX_ISSUE_FOUR_STATE_PASS checks=%0d",checks);$finish;end endmodule']
    bench = out/'tb_matrix_issue.sv'
    bench.write_text('\n'.join(lines)+'\n')
    records = []
    for mode in ('generic', 'fpga'):
        defines = [] if mode == 'generic' else ['-DSYNTHESIS=1', '-DXILINX_FPGA=1']
        formal_defines = ['-USYNTHESIS', '-UXILINX_FPGA'] if mode == 'generic' else defines
        for width in widths:
            log = checks.worker(['read_slang --top matrix_issue_model '+
                shlex.join([*formal_defines, f'-GREG_WIDTH={width}', str(model), *map(str, inputs)]),
                'setattr -mod -unset keep_hierarchy', 'setattr -unset keep_hierarchy',
                'prep -top matrix_issue_model -flatten',
                'sat -verify -prove equal 1 -show-inputs'], out, f'{mode}_binding_{width}')
            if 'SUCCESS!' not in log:
                raise RuntimeError('矩阵发送条件证明未完成')
        binary = out/(mode+'.vvp')
        checks.run(['iverilog', '-g2012', '-s', 'tb', *defines, '-o', binary,
                    model, *inputs, bench], out/(mode+'_compile.log'))
        log = checks.run(['vvp', binary], out/(mode+'_four_state.log'))
        count = re.search(r'MATRIX_ISSUE_FOUR_STATE_PASS checks=(\d+)', log)
        if not count:
            raise RuntimeError('矩阵发送四态比较未完成')
        records.append(dict(mode=mode, reg_widths=widths, formal_profiles=len(widths),
                            four_state_checks=int(count[1]), passed=True,
                            log_sha256=checks.digest(out/(mode+'_four_state.log'))))
        print(log, flush=True)
    return records


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--reference', default='27771314')
    parser.add_argument('--section', choices=('control', 'four-state', 'all'), default='all')
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    parent = ROOT/'rtl/npu/top/npu_matrix_engine.sv'
    source = parent.read_text()
    available = expression(source, 'u_bias_zero', 'i_bias_available')
    reused = expression(source, 'u_npu_controller', 'bias_sleep')
    valid = expression(source, 'u_npu_controller', 'bias_valid')
    if valid != 'bias_group_valid' or reused != 'bias_load_sleep':
        raise RuntimeError('矩阵控制器偏置端口需要更新完整输入模型')
    names = set(re.findall(r'\b[a-zA-Z_]\w*\b', available))
    if not names <= {'bias_group_valid', 'bias_load_sleep', 'bias_sleep'}:
        raise RuntimeError('矩阵外部偏置资格包含尚未建模的输入')
    revision = subprocess.check_output(['git', 'rev-parse', args.reference], cwd=ROOT, text=True).strip()
    snapshots = {}
    for label in ('reference', 'current'):
        folder = out/label
        folder.mkdir(exist_ok=True)
        snapshots[label] = []
        for relative in (*checks.CHANGED, *checks.ADDED) if label == 'current' else checks.CHANGED:
            target = folder/Path(relative).name
            target.write_bytes((ROOT/relative).read_bytes() if label == 'current' else
                subprocess.check_output(['git', 'show', revision+':'+relative], cwd=ROOT))
            snapshots[label].append(target)
    common = [ROOT/path for path in checks.COMMON]
    production = [parent, *[ROOT/p for p in (*checks.CHANGED, *checks.ADDED, *checks.COMMON)]]
    hashes = {str(p.relative_to(ROOT)): checks.digest(p) for p in production}
    result = dict(reference=revision, actual_bias_available=available,
                  controller_bias_reused=reused, independent_bias_sleep_inputs=True)
    if args.section in ('control', 'all'):
        original_model = checks.control_model

        def actual_model(reference, external, current):
            model = original_model(reference, external, current)
            if external:
                model = model.replace('\n);', ',\ninput wire bias_load_sleep\n);', 1)
                model = model.replace('.bias_sleep(bias_sleep)', '.bias_sleep('+reused+')')
                if current:
                    model = model.replace('.i_bias_available(bias_valid||bias_sleep)',
                        '.i_bias_available('+available.replace('bias_group_valid', 'bias_valid')+')')
            return model

        checks.control_model = actual_model
        reference_text = (out/'reference/npu_controller.sv').read_text()
        result['controller'] = checks.control_proofs(out, snapshots, common, reference_text)
    if args.section in ('four-state', 'all'):
        result['combination'] = four_state(out, [*snapshots['current'], *common], available, reused)
    result.update(passed=True, source_sha256=hashes, runner_sha256=checks.digest(Path(__file__)))
    if any(checks.digest(ROOT/path) != digest for path, digest in hashes.items()):
        raise RuntimeError('检查期间生产源码发生变化')
    (out/'summary.json').write_text(json.dumps(result, ensure_ascii=False, indent=2)+'\n')
    print('MATRIX_ISSUE_BINDING_PASS', args.section, flush=True)


if __name__ == '__main__':
    main()
