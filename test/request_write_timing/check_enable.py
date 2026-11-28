#!/usr/bin/env python3
"""穷举字段写入许可的全部六输入四态组合，并证明两个字段组的二态函数。"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def run(command, log):
    with log.open('w') as stream:
        subprocess.run(list(map(str, command)), stdout=stream, stderr=subprocess.STDOUT,
                       check=True, timeout=120)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    rtl = ROOT / 'rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_write_enable.sv'
    rtl_hash = digest(rtl)
    instance = '''
  wire ready=stimulus[5],active=stimulus[4],error=stimulus[3];
  wire issue=stimulus[2],valid=stimulus[1],preissued=stimulus[0];
  wire request_valid=!error && (issue || (valid && !preissued));
  wire [1:0] actual;
  wire [1:0] expected={ready && (!active || request_valid) && !(active && issue),
                       ready && (!active || request_valid)};
  for(genvar group=0;group<2;group++)begin:g_write
    conv_im2col_request_write_enable #(.p_metadata(group)) dut(
      .i_capture_ready(ready),.i_lookahead_active(active),.i_error(error),
      .i_lookahead_issue(issue),.i_request_valid(valid),.i_lookahead_preissued(preissued),
      .o_write(actual[group]));
  end
'''
    results = []
    for mode, defines in [('generic', '`undef SYNTHESIS\n`undef XILINX_FPGA\n'),
                           ('fpga', '`define SYNTHESIS 1\n`define XILINX_FPGA 1\n')]:
        prefix = defines + f'`include "{rtl}"\n'
        formal, script, log = [out / (mode + suffix) for suffix in ('_formal.sv', '.ys', '_formal.log')]
        formal.write_text(prefix + 'module proof(input logic[5:0] stimulus);\n' + instance +
                          'always_comb assert(actual==expected);\nendmodule\n')
        script.write_text(f'read_slang --top proof {formal}\n'
            'setattr -mod -unset keep_hierarchy\nsetattr -unset keep_hierarchy\n'
            'prep -top proof -flatten\nchformal -lower\nsat -verify -prove-asserts -show-inputs\n')
        run([sys.executable, ROOT / 'scripts/fpga/open_fpga_synth.py', '--worker', script], log)
        assert 'SUCCESS' in log.read_text()
        tb = out / (mode + '_tb.sv')
        tb.write_text(prefix + 'module tb;\nlogic[5:0] stimulus;\n' + instance + '''
  function automatic logic value4(input integer value);
    case(value)0:value4=0;1:value4=1;2:value4=1'bx;default:value4=1'bz;endcase
  endfunction
  initial begin
    for(integer pattern=0;pattern<4096;pattern++)begin
      for(integer bit_index=0;bit_index<6;bit_index++)
        stimulus[bit_index]=value4((pattern>>(2*bit_index))&3);
      #1;if(actual!==expected)$fatal(1,"REQUEST_WRITE_ENABLE pattern=%0d",pattern);
    end
    $display("REQUEST_WRITE_ENABLE_PASS patterns=4096 field_groups=2");$finish;
  end
endmodule
''')
        binary, simulation = out / (mode + '.vvp'), out / (mode + '_four_state.log')
        run(['iverilog', '-g2012', '-s', 'tb', '-o', binary, tb], out / (mode + '_compile.log'))
        run(['vvp', binary], simulation)
        assert 'REQUEST_WRITE_ENABLE_PASS' in simulation.read_text()
        results.append(dict(mode=mode, formal_passed=True, four_state_patterns=4096,
            field_groups=2, formal_log_sha256=digest(log), four_state_log_sha256=digest(simulation)))
    assert digest(rtl) == rtl_hash
    (out / 'summary.json').write_text(json.dumps(dict(passed=True, input_constraints=[],
        exhaustive_four_state=True, source_sha256={str(rtl): rtl_hash}, results=results), indent=2) + '\n')
    print('REQUEST_WRITE_ENABLE_PASS patterns=8192 field_groups=2', flush=True)


if __name__ == '__main__':
    main()
