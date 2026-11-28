#!/usr/bin/env python3
"""比较请求数据的直接控制选择与过程式独热编码，穷举每位的全部四态组合。"""
import argparse
import hashlib
import json
from pathlib import Path
import shlex
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
RTL = ROOT / 'rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_data_select.sv'


def run(command, path):
    with path.open('w') as stream:
        subprocess.run(list(map(str, command)), cwd=ROOT, stdout=stream,
                       stderr=subprocess.STDOUT, check=True, timeout=120)


def model(width):
    return f'''wire issue=stimulus[{3*width+1}],continuing=stimulus[{3*width}];
wire [{width-1}:0] normal=stimulus[{width-1}:0];
wire [{width-1}:0] seed=stimulus[{2*width-1}:{width}];
wire [{width-1}:0] following=stimulus[{3*width-1}:{2*width}];
wire [{width-1}:0] actual;
logic [{width-1}:0] expected;
logic [2:0] selected;
conv_im2col_request_data_select #(.p_width({width})) u_actual(
 .i_issue(issue),.i_continuing(continuing),.i_normal(normal),.i_seed(seed),
 .i_following(following),.o_data(actual));
always_comb begin
 selected=3'b001;
 if(issue)selected=continuing ? 3'b100 : 3'b010;
 expected=({{{width}{{selected[0]}}}}&normal)|({{{width}{{selected[1]}}}}&seed)|
          ({{{width}{{selected[2]}}}}&following);
 case(selected)
  3'b001:expected=normal;
  3'b010:expected=seed;
  3'b100:expected=following;
  default:begin end
 endcase
end
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    out = args.out.resolve(); out.mkdir(parents=True, exist_ok=True)
    digest = hashlib.sha256(RTL.read_bytes()).hexdigest()
    summary = dict(passed=False, input_constraints=[], source_sha256={str(RTL):digest}, results=[])
    for mode, flags in [('generic', []), ('synthesis', ['-DSYNTHESIS=1','-DXILINX_FPGA=1'])]:
        folder=out/mode; folder.mkdir(exist_ok=True)
        formal=folder/'proof.sv'
        formal.write_text('module proof(input logic [193:0] stimulus);\n'+model(64)+
                          'always_comb assert(actual==expected);\nendmodule\n')
        script=folder/'proof.ys'
        script.write_text('read_slang --top proof '+shlex.join(flags+[str(RTL),str(formal)])+
            '\nsetattr -mod -unset keep_hierarchy\nsetattr -unset keep_hierarchy\n'
            'prep -top proof -flatten\nchformal -lower\nsat -verify -prove-asserts -show-inputs\n')
        run([sys.executable,ROOT/'scripts/fpga/open_fpga_synth.py','--worker',script],folder/'proof.log')
        assert 'SUCCESS' in (folder/'proof.log').read_text()
        tb=folder/'tb.sv'
        tb.write_text('module tb;\nlogic [4:0] stimulus;\n'+model(1)+'''
function automatic logic value4(input integer value);
 case(value)0:value4=0;1:value4=1;2:value4=1'bx;default:value4=1'bz;endcase
endfunction
initial begin
 for(integer pattern=0;pattern<1024;pattern++)begin
  for(integer b=0;b<5;b++)stimulus[b]=value4((pattern>>(2*b))&3);
  #1;if(actual!==expected)$fatal(1,"DATA_SELECT_FOUR_STATE pattern=%0d expected=%b actual=%b",pattern,expected,actual);
 end
 $display("DATA_SELECT_FOUR_STATE_PASS patterns=1024");$finish;
end
endmodule
''')
        binary=folder/'tb.vvp'
        run(['iverilog','-g2012',*flags,'-s','tb','-o',binary,RTL,tb],folder/'compile.log')
        run(['vvp',binary],folder/'four_state.log')
        assert 'DATA_SELECT_FOUR_STATE_PASS' in (folder/'four_state.log').read_text()
        summary['results'].append(dict(mode=mode,formal_passed=True,formal_input_bits=194,
                                       formal_output_bits=64,four_state_patterns=1024))
    assert hashlib.sha256(RTL.read_bytes()).hexdigest()==digest
    summary['passed']=True
    (out/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
    print(json.dumps(dict(passed=True,formal_cases=2,exhaustive_four_state_patterns=2048)))


if __name__=='__main__':
    main()
