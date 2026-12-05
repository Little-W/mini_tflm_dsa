#!/usr/bin/env python3
"""验证五路请求地址选择的完整位向量与四态掩码归并语义。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import runpy
import shlex
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'rtl/npu/conv/im2col/request/context/conv_request_address_select.sv'
REFERENCE = ROOT / 'rtl/npu/conv/im2col/shared/conv_group_range_select.sv'


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def execute(command, log, timeout=300):
    with log.open('w') as stream:
        subprocess.run(list(map(str, command)), cwd=ROOT, stdout=stream,
                       stderr=subprocess.STDOUT, check=True, timeout=timeout)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    model = out / 'comparison.sv'
    model.write_text('''module comparison #(parameter integer p_width=32)(
 input wire [4:0] i_select,
 input wire [4:0][p_width-1:0] i_data,
 output wire o_equivalent
);
wire [p_width-1:0] actual,reference,expected;
conv_request_address_select #(.p_width(p_width)) u_actual(
 .i_select(i_select),.i_data(i_data),.o_data(actual));
conv_group_range_select #(.p_choices(5),.p_width(p_width)) u_reference(
 .i_select(i_select),.i_data(i_data),.o_data(reference));
assign expected=(i_data[0]&{p_width{i_select[0]}})|
 (i_data[1]&{p_width{i_select[1]}})|(i_data[2]&{p_width{i_select[2]}})|
 (i_data[3]&{p_width{i_select[3]}})|(i_data[4]&{p_width{i_select[4]}});
assign o_equivalent=(actual===reference)&&(actual===expected);
endmodule
''')
    resolve = runpy.run_path(str(ROOT / 'scripts/rtl/source_files.py'))['with_dependencies']
    sources = resolve([SOURCE, REFERENCE, model], ROOT)
    hashes = {str(path.relative_to(ROOT)): digest(path) for path in sources if path.is_relative_to(ROOT)}
    formal = []
    for width in (1, 16, 32, 64):
        script, log = out / f'width_{width}.ys', out / f'width_{width}.log'
        script.write_text(shlex.join(['read_slang', '--top', 'comparison', '-DSYNTHESIS=1',
            f'-Gp_width={width}', *map(str, sources)]) +
            '\nprep -top comparison -flatten\nsat -verify -prove o_equivalent 1\n')
        execute([sys.executable, ROOT / 'scripts/fpga/open_fpga_synth.py', '--worker', script], log)
        if 'SUCCESS!' not in log.read_text():
            raise RuntimeError('完整五路选择形式证明未完成')
        formal.append(dict(width=width, passed=True, log_sha256=digest(log)))
    bench = out / 'tb.sv'
    bench.write_text('''module tb;
logic [9:0] scalar;
logic [324:0] wide;
wire scalar_equal,wide_equal;
comparison #(.p_width(1)) u_scalar(.i_select(scalar[4:0]),.i_data(scalar[9:5]),.o_equivalent(scalar_equal));
comparison #(.p_width(64)) u_wide(.i_select(wide[4:0]),.i_data(wide[324:5]),.o_equivalent(wide_equal));
logic [324:0] seen_zero,seen_one,seen_x,seen_z;
integer rng=32'h726d4913;
function automatic integer random_word;
 rng=rng^(rng<<13);rng=rng^(rng>>17);rng=rng^(rng<<5);return rng;
endfunction
function automatic logic symbol(input integer value);
 case(value) 0:return 1'b0;1:return 1'b1;2:return 1'bx;default:return 1'bz;endcase
endfunction
initial begin
 seen_zero='0;seen_one='0;seen_x='0;seen_z='0;wide='0;scalar='0;
 if($bits(wide)!=325 || $bits(scalar)!=10)$fatal(1,"stimulus width");
 for(integer sample=0;sample<1048576;sample++)begin
  for(integer bit_index=0;bit_index<10;bit_index++)
   scalar[bit_index]=symbol((sample>>(2*bit_index))&3);
  #1;if(scalar_equal!==1'b1)$fatal(1,"scalar sample=%0d",sample);
 end
 for(integer sample=0;sample<8192;sample++)begin
  for(integer bit_index=0;bit_index<325;bit_index+=32)wide[bit_index+:32]=random_word();
  case(sample%16)
   0:wide='0;1:wide='1;2:wide='x;3:wide='z;
   4,5,6,7:wide[sample%325]=1'bx;
   8,9,10,11:wide[sample%325]=1'bz;
   default:begin end
  endcase
  for(integer bit_index=0;bit_index<325;bit_index++)begin
   case(wide[bit_index])
    1'b0:seen_zero[bit_index]=1;1'b1:seen_one[bit_index]=1;
    1'bx:seen_x[bit_index]=1;1'bz:seen_z[bit_index]=1;
   endcase
  end
  #1;if(wide_equal!==1'b1)$fatal(1,"wide sample=%0d",sample);
 end
 if((&seen_zero)!==1 || (&seen_one)!==1 || (&seen_x)!==1 || (&seen_z)!==1)
  $fatal(1,"four-state input coverage");
 $display("REQUEST_ADDRESS_FOUR_STATE_PASS scalar=1048576 wide=8192 input_bits=325");$finish;
end
endmodule
''')
    binary, log = out / 'four_state.vvp', out / 'four_state.log'
    execute(['iverilog', '-g2012', '-s', 'tb', '-o', binary, *sources, bench], out / 'compile.log')
    execute(['vvp', binary], log, timeout=600)
    if 'REQUEST_ADDRESS_FOUR_STATE_PASS' not in log.read_text():
        raise RuntimeError('请求地址选择四态检查未完成')
    if any(digest(ROOT / name) != value for name, value in hashes.items()):
        raise RuntimeError('验证期间源码发生变化')
    report = dict(passed=True, formal=formal, scalar_exhaustive_four_state=1048576,
        wide_four_state_samples=8192, wide_input_bits=325, all_input_bits_cover_01xz=True,
        assumptions=[], source_sha256=hashes, four_state_log_sha256=digest(log))
    (out / 'summary.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
    print('REQUEST_ADDRESS_PASS formal=4 four_state=1056768', flush=True)


if __name__ == '__main__':
    main()
