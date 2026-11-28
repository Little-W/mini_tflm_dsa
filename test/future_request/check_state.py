#!/usr/bin/env python3
"""用独立预约计数检查单项提前读取的状态保持、清空顺序和四态输入。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import shlex
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]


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
    source = ROOT / 'rtl/npu/conv/conv_im2col_future_request.sv'
    source_hash = digest(source)
    model = out / 'model.sv'
    model.write_text('''module comparison(
 input logic i_clk,i_rst_n,
 input logic [3:0] i_clear,
 input logic i_wait,i_selected,i_row_reserved,i_capture_ready,i_consume,
 output logic o_equivalent
);
logic [1:0] tokens;
wire issue,preissued;
wire expected_issue=(tokens===2'd0)&&(i_clear===4'd0)&&
 (i_wait===1'b1)&&(i_selected===1'b1)&&(i_row_reserved===1'b0);
wire expected_preissued=(tokens===2'd1)&&(i_clear===4'd0);
conv_im2col_future_request dut(.i_clk,.i_rst_n,.i_clear,.i_wait,.i_selected,
 .i_row_reserved,.i_capture_ready,.i_consume,.o_issue(issue),.o_preissued(preissued));
// 下一项进入请求寄存器后占用一个预约，当前输出推进或任务清空时释放。
always_ff @(posedge i_clk or negedge i_rst_n)begin
 if(!i_rst_n)tokens<=0;
 else if((|i_clear)||i_consume)tokens<=0;
 else if(expected_issue && i_capture_ready)tokens<=tokens+2'd1;
end
assign o_equivalent=(issue===expected_issue)&&(preissued===expected_preissued)&&
 (tokens[1]===1'b0)&&(dut.g_enabled.issued_q===tokens[0]);
endmodule
''')
    script = out / 'proof.ys'
    script.write_text(shlex.join(['read_slang', '--top', 'comparison', '-DSYNTHESIS=1', str(source), str(model)])+
        '\nprep -top comparison -flatten\nasync2sync\nopt -full\n'
        'sat -verify -seq 1 -set i_rst_n 0 -prove o_equivalent 1\n'
        'sat -verify -tempinduct -seq 3 -set-init-zero -prove o_equivalent 1\n')
    execute([sys.executable, ROOT / 'scripts/fpga/open_fpga_synth.py', '--worker', script], out / 'proof.log')
    if 'SUCCESS!' not in (out / 'proof.log').read_text():
        raise RuntimeError('预约状态归纳未完成')
    bench = out / 'tb.sv'
    bench.write_text('''module tb;
logic clk=0,rst_n=0;
logic [9:0] stimulus;
logic state_value;
logic [8:0] fields;
wire equivalent;
wire [3:0] clear=fields[8:5];
comparison u_compare(.i_clk(clk),.i_rst_n(rst_n),.i_clear(clear),
 .i_wait(fields[4]),.i_selected(fields[3]),.i_row_reserved(fields[2]),
 .i_capture_ready(fields[1]),.i_consume(fields[0]),.o_equivalent(equivalent));
function automatic logic symbol(input integer value);
 case(value)0:return 1'b0;1:return 1'b1;2:return 1'bx;default:return 1'bz;endcase
endfunction
initial begin
 fields=0;#1;clk=1;#1;clk=0;rst_n=1;
 for(integer sample=0;sample<1048576;sample++)begin
  clk=0;
  for(integer bit_index=0;bit_index<10;bit_index++)
   stimulus[bit_index]=symbol((sample>>(2*bit_index))&3);
  state_value=stimulus[9];fields=stimulus[8:0];
  force u_compare.dut.g_enabled.issued_q=state_value;
  force u_compare.tokens={1'b0,state_value};
  #1;if(equivalent!==1'b1)$fatal(1,"current state sample=%0d",sample);
  release u_compare.dut.g_enabled.issued_q;release u_compare.tokens;
  clk=1;#1;if(equivalent!==1'b1)$fatal(1,"next state sample=%0d",sample);
 end
 $display("FUTURE_STATE_FOUR_STATE_PASS samples=1048576 state_bits=1 input_bits=9");$finish;
end
endmodule
''')
    binary = out / 'four_state.vvp'
    execute(['iverilog', '-g2012', '-s', 'tb', '-o', binary, source, model, bench], out / 'compile.log')
    execute(['vvp', binary], out / 'four_state.log', timeout=600)
    assert 'FUTURE_STATE_FOUR_STATE_PASS' in (out / 'four_state.log').read_text()
    assert digest(source) == source_hash
    report = dict(passed=True, formal='actual reset and unbounded temporal induction', input_constraints=[],
        reset_proved=True, initial_state='actual zero-valued reset state',
        comparison='complete issue/preissued outputs and stored reservation count',
        four_state_samples=1048576, exhaustive_control_and_state_four_state=True,
        input_bits=9, state_bits=1, source_sha256={str(source.relative_to(ROOT)): source_hash},
        proof_log_sha256=digest(out / 'proof.log'), four_state_log_sha256=digest(out / 'four_state.log'))
    (out / 'summary.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
    print('FUTURE_STATE_PASS', flush=True)


if __name__ == '__main__':
    main()
