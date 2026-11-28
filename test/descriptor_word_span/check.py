#!/usr/bin/env python3
"""证明数据字范围的完整模加比较，并逐位检查输入四态与溢出边界。"""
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

ROOT = Path(__file__).resolve().parents[2]
SHIFTS = (1, 2, 3, 4, 5, 6, 8, 16, 31, 32)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    model = out/'model.sv'
    model.write_text('''// 完整三十二位无符号加法及比较定义数据字范围。
module span_model #(parameter SHIFT=3)(
 input wire [SHIFT-1:0] offset, // 完整数据字内偏移
 input wire [31:0] bytes, // 未限定范围的字节数
 output wire expected, // 完整模加参考结果
 output wire actual, // 分段实现结果
 output wire equal // 两种公开结果一致
);
localparam integer WORD_BYTES=1<<SHIFT;
assign expected=32'(offset)+bytes<=32'(WORD_BYTES);
conv_descriptor_word_span #(.p_word_shift(SHIFT)) u_current(
 .i_offset(offset),.i_bytes(bytes),.o_inside(actual));
assign equal=expected===actual;
endmodule
''')
    resolver = runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies']
    sources = resolver([model], ROOT)
    hashes = {str(p): digest(p) for p in [*sources, Path(__file__)]}
    text = '''// 两个完整字段独立覆盖边界、溢出和多位未知输入。
module tb;
reg [63:0] stimulus=0,known;
wire [31:0] offset=stimulus[63:32],bytes=stimulus[31:0];
integer coverage[64][4];integer samples=0,checks=0,inside_count=0,outside_count=0;
integer seed=32'h6135bd32;
function automatic logic four(input integer value);
 case(value)0:four=0;1:four=1;2:four=1'bx;default:four=1'bz;endcase
endfunction
task automatic random_binary;
 for(integer index=0;index<64;index++)stimulus[index]=1'($random(seed));
endtask
'''
    for shift in SHIFTS:
        text += f'''wire expected_{shift},actual_{shift};
span_model #(.SHIFT({shift})) u{shift}(.offset(offset[{shift-1}:0]),.bytes(bytes),
 .expected(expected_{shift}),.actual(actual_{shift}),.equal());
'''
    text += 'task automatic check;begin #1;\n'
    for shift in SHIFTS:
        text += f'''checks++;if(expected_{shift}!==actual_{shift})
 $fatal(1,"SPAN shift={shift} input=%h expected=%b actual=%b",stimulus,expected_{shift},actual_{shift});
'''
    text += '''for(integer index=0;index<64;index++)begin
 case(stimulus[index])
  1'b0:coverage[index][0]++;1'b1:coverage[index][1]++;
  1'bx:coverage[index][2]++;1'bz:coverage[index][3]++;
 endcase
end
if(actual_4===1'b1)inside_count++;
if(actual_4===1'b0)outside_count++;
samples++;end endtask
initial begin
 if($bits(stimulus)!=64)$fatal(1,"SPAN_INPUT_WIDTH");
 for(integer index=0;index<64;index++)for(integer symbol=0;symbol<4;symbol++)coverage[index][symbol]=0;
 // 三十二位加法发生回绕时同样使用完整比较结果。
 for(integer low=0;low<256;low++)begin
  for(integer high=0;high<8;high++)begin
   stimulus[63:32]=32'(low);
   case(high)
    0:stimulus[31:0]=0;1:stimulus[31:0]=8;
    2:stimulus[31:0]=16;3:stimulus[31:0]=32;
    4:stimulus[31:0]=32'hffffff00+32'(low);
    5:stimulus[31:0]=-32'(low);6:stimulus[31:0]=16-32'(low);
    default:stimulus[31:0]=32'hffffffff;
   endcase
   check();
  end
 end
 for(integer sample=0;sample<4096;sample++)begin random_binary();check();end
 for(integer context_id=0;context_id<8;context_id++)begin
  random_binary();known=stimulus;
  for(integer index=0;index<64;index++)for(integer symbol=0;symbol<4;symbol++)begin
   stimulus=known;stimulus[index]=four(symbol);check();
  end
 end
 for(integer sample=0;sample<4096;sample++)begin
  for(integer index=0;index<64;index++)stimulus[index]=four($random(seed)&3);
  check();
 end
 for(integer index=0;index<64;index++)for(integer symbol=0;symbol<4;symbol++)
  if(coverage[index][symbol]==0)$fatal(1,"SPAN_COVERAGE bit=%0d symbol=%0d",index,symbol);
 if(inside_count==0||outside_count==0)$fatal(1,"SPAN_EVENTS");
 $display("WORD_SPAN_FOUR_STATE_PASS samples=%0d checks=%0d input_bits=64 symbols=4 inside=%0d outside=%0d",samples,checks,inside_count,outside_count);
 $finish;
end
endmodule
'''
    bench = out/'tb.sv'
    bench.write_text(text)
    results = []
    for mode in ('generic', 'synthesis'):
        defines = [] if mode == 'generic' else ['-DSYNTHESIS=1', '-DXILINX_FPGA=1']
        formal_defines = ['-USYNTHESIS', '-UXILINX_FPGA'] if mode == 'generic' else defines
        for shift in SHIFTS:
            script, log = out/f'{mode}_{shift}.ys', out/f'{mode}_{shift}.log'
            script.write_text(shlex.join(['read_slang', '--top', 'span_model', *formal_defines,
                                         f'-GSHIFT={shift}', *map(str, sources)]) + '\n' +
                              'prep -top span_model -flatten\nsat -verify -prove equal 1 -show-inputs\n')
            with log.open('w') as stream:
                subprocess.run([sys.executable, ROOT/'scripts/fpga/open_fpga_synth.py', '--worker', script],
                               stdout=stream, stderr=subprocess.STDOUT, check=True, timeout=180)
            if 'SUCCESS!' not in log.read_text():
                raise RuntimeError('数据字范围形式检查未完成')
        binary = out/(mode + '.vvp')
        commands = [['iverilog', '-g2012', '-s', 'tb', *defines, '-o', str(binary),
                     *map(str, sources), str(bench)], ['vvp', str(binary)]]
        for label, command in zip(('compile', 'four_state'), commands):
            with (out/f'{mode}_{label}.log').open('w') as stream:
                subprocess.run(command, stdout=stream, stderr=subprocess.STDOUT, check=True, timeout=300)
        log = out/f'{mode}_four_state.log'
        match = re.search(r'^WORD_SPAN_FOUR_STATE_PASS (.*)$', log.read_text(), re.M)
        if match is None:
            raise RuntimeError('数据字范围四态检查未完成')
        counts = {name: int(value) for name, value in re.findall(r'(\w+)=(\d+)', match[1])}
        results.append(dict(mode=mode, formal_profiles=len(SHIFTS), passed=True, **counts,
                            log_sha256=digest(log)))
        print(match[0], flush=True)
    if hashes != {str(p): digest(p) for p in [*sources, Path(__file__)]}:
        raise RuntimeError('验证期间输入源码发生变化')
    report = dict(passed=True, word_shifts=SHIFTS, external_input_assumptions=[],
                  source_sha256=hashes, results=results)
    (out/'summary.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')


if __name__ == '__main__':
    main()
