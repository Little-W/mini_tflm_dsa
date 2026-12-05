#!/usr/bin/env python3
"""比较提前请求的候选与清空条件分解，穷举八个控制输入的全部四态组合。"""
import argparse
import hashlib
import json
from pathlib import Path
import shlex
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[2]
HERE=Path(__file__).resolve().parent


def run(command,path):
    with path.open('w') as stream:
        subprocess.run(list(map(str,command)),cwd=ROOT,stdout=stream,
                       stderr=subprocess.STDOUT,check=True,timeout=120)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path,required=True)
    parser.add_argument('--row-source',type=Path,default=ROOT/'rtl/npu/conv/im2col/request/row_lookahead/conv_im2col_row_lookahead.sv')
    parser.add_argument('--helper-source',type=Path,default=ROOT/'rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_preissued.sv')
    args=parser.parse_args()
    out=args.out.resolve();out.mkdir(parents=True,exist_ok=True)
    reference=HERE/'reference/conv_im2col_row_lookahead_reference.sv'
    current=args.row_source.resolve();helper=args.helper_source.resolve()
    hashes={str(p):hashlib.sha256(p.read_bytes()).hexdigest() for p in (reference,current,helper)}
    models=[]
    for label,source in [('reference',reference),('current',current)]:
        text=source.read_text()
        block=text[text.index('  always_comb begin\n    o_active ='):text.index('  assign capture =')]
        block=block.replace('i_next_row <= issued_row_q','range_fits')
        header=f'''module {label}(input logic [7:0] stimulus,output logic [1:0] observed);
localparam bit p_enabled=1'b1;
wire active_q=stimulus[7],format_ready=stimulus[6],i_stream=stimulus[5],range_fits=stimulus[4];
wire [3:0] clear_conditions=stimulus[3:0];
wire i_clear=|clear_conditions,drained=1'b0;
wire continuing_ready=1'b0,seed_ready=1'b0;
logic o_active,o_issue,o_preissued,o_continuing,o_preissued_candidate;
'''
        finish=('assign observed={2{o_preissued}};\n' if label=='reference' else '''
assign observed[1]=o_preissued;
conv_im2col_request_preissued u_final(
 .i_candidate(o_preissued_candidate),.i_clear(clear_conditions),.o_preissued(observed[0]));
''')
        models.append(header+block+finish+'endmodule\n')
    model=out/'functions.sv';model.write_text('\n'.join(models))
    body='''wire [1:0] actual,expected;
reference u_reference(.stimulus,.observed(expected));
current u_current(.stimulus,.observed(actual));
'''
    summary=dict(passed=False,input_constraints=[],actual_row_expressions=True,
                 source_sha256=hashes,results=[])
    for mode,flags in [('generic',[]),('synthesis',['-DSYNTHESIS=1','-DXILINX_FPGA=1'])]:
        folder=out/mode;folder.mkdir(exist_ok=True)
        proof=folder/'proof.sv'
        proof.write_text('module proof(input logic [7:0] stimulus);\n'+body+
                         'always_comb assert(actual==expected);\nendmodule\n')
        script=folder/'proof.ys'
        script.write_text('read_slang --top proof '+shlex.join(flags+[str(helper),str(model),str(proof)])+
            '\nsetattr -mod -unset keep_hierarchy\nsetattr -unset keep_hierarchy\n'
            'prep -top proof -flatten\nchformal -lower\nsat -verify -prove-asserts -show-inputs\n')
        run([sys.executable,ROOT/'scripts/fpga/open_fpga_synth.py','--worker',script],folder/'proof.log')
        assert 'SUCCESS' in (folder/'proof.log').read_text()
        tb=folder/'tb.sv'
        tb.write_text('module tb;\nlogic [7:0] stimulus;\n'+body+'''
function automatic logic value4(input integer value);
 case(value)0:value4=0;1:value4=1;2:value4=1'bx;default:value4=1'bz;endcase
endfunction
initial begin
 for(integer pattern=0;pattern<65536;pattern++)begin
  for(integer b=0;b<8;b++)stimulus[b]=value4((pattern>>(2*b))&3);
  #1;if(actual!==expected)$fatal(1,"PREISSUED_FOUR_STATE pattern=%0d actual=%b expected=%b",pattern,actual,expected);
 end
 $display("PREISSUED_FOUR_STATE_PASS patterns=65536");$finish;
end
endmodule
''')
        binary=folder/'tb.vvp'
        run(['iverilog','-g2012',*flags,'-s','tb','-o',binary,helper,model,tb],folder/'compile.log')
        run(['vvp',binary],folder/'four_state.log')
        assert 'PREISSUED_FOUR_STATE_PASS' in (folder/'four_state.log').read_text()
        summary['results'].append(dict(mode=mode,formal_passed=True,four_state_patterns=65536,
            legacy_output_compared=True,late_clear_output_compared=True))
    assert all(hashlib.sha256(Path(p).read_bytes()).hexdigest()==h for p,h in hashes.items())
    summary['passed']=True
    (out/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
    print(json.dumps(dict(passed=True,formal_cases=2,exhaustive_four_state_patterns=131072)))


if __name__=='__main__':
    main()
