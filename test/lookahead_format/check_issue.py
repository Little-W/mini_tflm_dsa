#!/usr/bin/env python3
"""比较提前请求的完整六输入条件，穷举全部四态组合。"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--out',type=Path,required=True)
args = parser.parse_args()
OUT = args.out.resolve()
OUT.mkdir(parents=True,exist_ok=True)
RESULTS = OUT
RESULTS.mkdir(exist_ok=True)
ENV = dict(os.environ, PYTHONDONTWRITEBYTECODE='1')
RTL = ROOT / 'rtl/npu/conv/conv_im2col_lookahead_issue.sv'


def run(command, log):
    with log.open('w') as stream:
        subprocess.run(list(map(str,command)), cwd=ROOT, env=ENV,
                       stdout=stream,stderr=subprocess.STDOUT,check=True,timeout=120)


body = '''wire format_ready=stimulus[5],stream=stimulus[4],active=stimulus[3];
wire seed_range=stimulus[2],continuing_range=stimulus[1],clear=stimulus[0];
wire seed_ready=format_ready && stream && seed_range;
wire continuing_ready=format_ready && stream && continuing_range;
wire actual;
logic expected;
conv_im2col_lookahead_issue u_actual (
  .i_format_ready(format_ready),.i_stream(stream),.i_active(active),
  .i_seed_range(seed_range),.i_continuing_range(continuing_range),.i_clear(clear),
  .o_issue(actual)
);
always_comb begin
  expected=1'b0;
  if(active)begin
    case(continuing_ready && !clear)
      1'b1:expected=1'b1;
      default:begin end
    endcase
  end else begin
    case(seed_ready && !clear)
      1'b1:expected=1'b1;
      default:begin end
    endcase
  end
end
'''
summary = {'input_constraints':[], 'source_sha256':{str(RTL):hashlib.sha256(RTL.read_bytes()).hexdigest()},
           'modes':[], 'passed':False}
for mode,flags in [('generic',[]),('synthesis',['-DSYNTHESIS=1','-DXILINX_FPGA=1'])]:
    folder=RESULTS/mode
    folder.mkdir(exist_ok=True)
    formal=folder/'proof.sv'
    formal.write_text('module proof(input logic [5:0] stimulus);\n'+body+
                      'always_comb assert(actual==expected);\nendmodule\n')
    script=folder/'proof.ys'
    script.write_text('read_slang --top proof '+shlex.join([*flags,str(RTL),str(formal)])+
        '\nsetattr -mod -unset keep_hierarchy\nsetattr -unset keep_hierarchy\n'
        'prep -top proof -flatten\nchformal -lower\nsat -verify -prove-asserts -show-inputs\n')
    run([sys.executable,ROOT/'scripts/fpga/open_fpga_synth.py','--worker',script],folder/'proof.log')
    assert 'SUCCESS' in (folder/'proof.log').read_text()
    tb=folder/'tb.sv'
    tb.write_text('module tb;\nlogic [5:0] stimulus;\n'+body+'''
function automatic logic value4(input integer value);
  case(value)0:value4=0;1:value4=1;2:value4=1'bx;default:value4=1'bz;endcase
endfunction
initial begin
  for(integer pattern=0;pattern<4096;pattern++)begin
    for(integer b=0;b<6;b++)stimulus[b]=value4((pattern>>(2*b))&3);
    #1;if(actual!==expected)$fatal(1,"ISSUE_FOUR_STATE pattern=%0d expected=%b actual=%b",pattern,expected,actual);
  end
  $display("ISSUE_FOUR_STATE_PASS patterns=4096");$finish;
end
endmodule
''')
    binary=folder/'tb.vvp'
    run(['iverilog','-g2012',*flags,'-s','tb','-o',binary,RTL,tb],folder/'compile.log')
    run(['vvp',binary],folder/'four_state.log')
    assert 'ISSUE_FOUR_STATE_PASS' in (folder/'four_state.log').read_text()
    summary['modes'].append(dict(mode=mode,sat_passed=True,four_state_passed=True,four_state_patterns=4096))
    print('ISSUE_VERIFICATION_PASS '+mode,flush=True)
assert hashlib.sha256(RTL.read_bytes()).hexdigest()==summary['source_sha256'][str(RTL)]
summary['passed']=True
(RESULTS/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
