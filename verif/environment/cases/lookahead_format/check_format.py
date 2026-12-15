#!/usr/bin/env python3
"""比较完整格式匹配函数，覆盖定宽常量、全部输入位及四态组合。"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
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
current_source = ROOT / 'rtl/npu/conv/conv_im2col_row_lookahead.sv'
reference_source = ROOT / 'test/request_write_timing/reference/conv_im2col_row_lookahead_reference.sv'
current_text = current_source.read_text()
reference_text = reference_source.read_text()
current_body = current_text[current_text.index('  localparam int unsigned p_format_width'):current_text.index(';', current_text.index('  assign format_ready'))+1]
reference_body = reference_text[reference_text.index('  assign format_ready'):reference_text.index('  assign seed_ready')]
header = '''module {name} #(
  parameter int unsigned p_size=16,p_count_width=$clog2(p_size+1),p_word_shift=4,
  parameter bit p_enabled=1
)(input conv_im2col_pkg::conv_cfg_t i_configuration,
  input logic[p_count_width-1:0] i_column,i_columns,i_active_columns,
  input logic[15:0] i_channel,i_initial_channel,
  input logic i_narrow,i_past_active,output logic o_match);
  localparam int unsigned p_word_bytes=1<<p_word_shift;
'''
models = OUT / 'format_constant_functions.sv'
models.write_text(header.format(name='format_original')+
    reference_body.replace('assign format_ready =','assign o_match =')+'endmodule\n'+
    header.format(name='format_grouped')+
    current_body.replace('assign format_ready =','assign o_match =')+'endmodule\n')
SOURCES = [ROOT / 'rtl/npu/conv/im2col/conv_im2col_pkg.sv', ROOT / 'rtl/common/zero_reduce.sv',
           ROOT / 'rtl/npu/conv/conv_im2col_format_match.sv', OUT / 'format_constant_functions.sv']


def run(command, path):
    with path.open('w') as stream:
        subprocess.run(list(map(str,command)), cwd=ROOT, env=ENV, stdout=stream,
                       stderr=subprocess.STDOUT, check=True, timeout=180)


def module_body(parameters):
    count = parameters['p_count_width']
    width = 292 + 3*count + 34
    declarations = f'''localparam integer W={width};
conv_im2col_pkg::conv_cfg_t i_configuration;
logic [{count-1}:0] i_column,i_columns,i_active_columns;
logic [15:0] i_channel,i_initial_channel;
logic i_narrow,i_past_active;
wire actual,expected;
assign {{i_configuration,i_column,i_columns,i_active_columns,i_channel,i_initial_channel,i_narrow,i_past_active}}=stimulus;
'''
    parameter_string = ','.join('.'+key+'('+str(value)+')' for key,value in parameters.items())
    connections = ','.join('.'+name+'('+name+')' for name in (
        'i_configuration','i_column','i_columns','i_active_columns','i_channel',
        'i_initial_channel','i_narrow','i_past_active'))
    declarations += f'format_original #({parameter_string}) u_original({connections},.o_match(expected));\n'
    declarations += f'format_grouped #({parameter_string}) u_grouped({connections},.o_match(actual));\n'
    return width,declarations


summary = {'input_constraints': [], 'profiles': [], 'passed': False,
           'source_sha256': {str(path):hashlib.sha256(path.read_bytes()).hexdigest() for path in SOURCES+[current_source,reference_source]}}
for index,parameters in enumerate(json.loads((HERE / 'profiles.json').read_text())):
    folder = RESULTS / str(index)
    folder.mkdir(exist_ok=True)
    width,body = module_body(parameters)
    formal = folder / 'proof.sv'
    formal.write_text(f'module proof(input logic [{width-1}:0] stimulus);\n' + body +
                      'always_comb assert(actual==expected);\nendmodule\n')
    script = folder / 'proof.ys'
    script.write_text('read_slang --top proof ' + shlex.join(map(str,SOURCES+[formal])) +
        '\nsetattr -mod -unset keep_hierarchy\nsetattr -unset keep_hierarchy\n'
        'prep -top proof -flatten\nchformal -lower\nsat -verify -prove-asserts -show-inputs\n')
    log = folder / 'proof.log'
    run([sys.executable,ROOT / 'scripts/fpga/open_fpga_synth.py','--worker',script],log)
    assert 'SUCCESS' in log.read_text()

    count = parameters['p_count_width']
    shift = parameters['p_word_shift']
    base = 34 + 3*count
    anchors = [0,1,2,18,34,34+count,34+2*count,base+2,base+212,base+196,
               base+180,base+84,base+260]
    tb = folder / 'tb.sv'
    tb.write_text(f'''`timescale 1ns/1ps
module tb;
logic [{width-1}:0] stimulus;
''' + body + f'''
logic [W-1:0] good;
conv_im2col_pkg::conv_cfg_t cfg_match;
bit [W-1:0] seen_zero='0,seen_one='0,seen_x='0,seen_z='0;
int unsigned random_state=32'h592d41ac;
integer checks=0;
integer anchors[0:12];
function automatic int unsigned random_word;
  random_state^=random_state<<13;random_state^=random_state>>17;random_state^=random_state<<5;
  return random_state;
endfunction
function automatic logic value4(input integer value);
  case(value)0:value4=0;1:value4=1;2:value4=1'bx;default:value4=1'bz;endcase
endfunction
task automatic check;
  #1;
  if(actual!==expected)$fatal(1,"FORMAT_FOUR_STATE sample=%0d expected=%b actual=%b",checks,expected,actual);
  for(integer b=0;b<W;b++)case(stimulus[b])
    1'b0:seen_zero[b]=1;1'b1:seen_one[b]=1;1'bx:seen_x[b]=1;1'bz:seen_z[b]=1;
  endcase
  checks++;
endtask
initial begin
  if($bits({{i_configuration,i_column,i_columns,i_active_columns,i_channel,i_initial_channel,i_narrow,i_past_active}})!=W)
    $fatal(1,"FORMAT_INPUT_WIDTH");
  {' '.join(f'anchors[{i}]={value};' for i,value in enumerate(anchors))}
  cfg_match='0;cfg_match.input_c=16'(1<<{shift});cfg_match.group_c=16'(1<<{shift});cfg_match.stride_w=16'd1;
  good={{cfg_match,{count}'(0),{count}'(1<<{shift}),{count}'(1<<{shift}),16'd0,16'd0,1'b0,1'b0}};
  for(integer background=0;background<14;background++)begin
    for(integer b=0;b<W;b++)for(integer v=0;v<4;v++)begin
      stimulus=good;
      if(background>0)stimulus[anchors[background-1]]=~good[anchors[background-1]];
      stimulus[b]=value4(v);check();
    end
  end
  for(integer sample=0;sample<1024;sample++)begin
    stimulus=good;
    for(integer b=0;b<W;b++)if((random_word()&31)==0)stimulus[b]=value4(random_word()&3);
    check();
  end
  if(!(&seen_zero)||!(&seen_one)||!(&seen_x)||!(&seen_z))$fatal(1,"FORMAT_INPUT_COVERAGE");
  $display("FORMAT_FOUR_STATE_PASS checks=%0d input_bits=%0d backgrounds=14",checks,W);
  $finish;
end
endmodule
''')
    profile_result = dict(parameters=parameters,sat_passed=True,four_state=[])
    for mode,flags in [('generic',[]),('synthesis',['-DSYNTHESIS=1','-DXILINX_FPGA=1'])]:
        binary = folder / (mode+'.vvp')
        run(['iverilog','-g2012',*flags,'-s','tb','-o',binary,*SOURCES,tb],folder/(mode+'_compile.log'))
        simulation = folder/(mode+'_four_state.log')
        run(['vvp',binary],simulation)
        text = simulation.read_text()
        assert 'FORMAT_FOUR_STATE_PASS' in text
        values = {key:int(value) for key,value in re.findall(r'(\w+)=(\d+)',text)}
        profile_result['four_state'].append(dict(mode=mode,passed=True,**values))
    summary['profiles'].append(profile_result)
    print('FORMAT_PROFILE_PASS '+str(index)+' '+json.dumps(parameters),flush=True)

assert all(hashlib.sha256(Path(path).read_bytes()).hexdigest()==expected
           for path,expected in summary['source_sha256'].items())
summary['passed']=True
(RESULTS/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
print('FORMAT_VERIFICATION_PASS',flush=True)
