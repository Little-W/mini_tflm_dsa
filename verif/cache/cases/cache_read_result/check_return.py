#!/usr/bin/env python3
"""检查生产返回过程的完整位向量、未知输入传播与保存事件。"""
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
FIELDS = [
    ('read_result_valid', '', lambda d,w,b: 1),
    ('response_count', '[DQ_CW-1:0]', lambda d,w,b: d.bit_length()),
    ('rsp_ready', '', lambda d,w,b: 1),
    ('saved_response_data', '[READ_WIDTH-1:0]', lambda d,w,b: b),
    ('saved_response_error', '', lambda d,w,b: 1),
    ('core_rsp_valid', '', lambda d,w,b: 1), ('core_rsp_ready', '', lambda d,w,b: 1),
    ('read_result_way', '[WI-1:0]', lambda d,w,b: max(1,(w-1).bit_length())),
    ('speculative_data', '[WAYS-1:0][READ_WIDTH-1:0]', lambda d,w,b: w*b),
]
PORTS = ',\n'.join('input logic '+width+' '+name for name,width,_ in FIELDS)
CONNECT = ','.join('.'+name+'('+name+')' for name,_,_ in FIELDS)
NAMES = ','.join(name for name,_,_ in FIELDS)
PARAMS = 'parameter integer DEMAND_DEPTH=2,WAYS=2,READ_WIDTH=64,DQ_CW=$clog2(DEMAND_DEPTH+1),WI=WAYS==1?1:$clog2(WAYS)'
REFERENCE = r'''
  logic queue_present, resident_hit, committed_read;
  logic [READ_WIDTH-1:0] selected_data;
  function automatic logic [READ_WIDTH-1:0] merge_data(
      input logic choice, input logic [READ_WIDTH-1:0] a,b);
    case(choice)
      1'b0: merge_data=b;
      1'b1: merge_data=a;
      default: for(integer bit_index=0;bit_index<READ_WIDTH;bit_index++) begin
        if(a[bit_index]===b[bit_index]) merge_data[bit_index]=a[bit_index];
        else merge_data[bit_index]=1'bx;
      end
    endcase
  endfunction
  function automatic logic merge_error(input logic choice,a,b);
    case(choice)
      1'b0: merge_error=b;
      1'b1: merge_error=a;
      default: merge_error=a===b ? a : 1'bx;
    endcase
  endfunction
  assign queue_present=response_count!=0;
  assign resident_hit=read_result_valid;
  assign committed_read=(resident_hit===1'b1) && (rsp_ready===1'b1);
  assign selected_data=speculative_data[read_result_way];
  assign observed={core_rsp_valid && core_rsp_ready && !committed_read,
      queue_present && saved_response_error,
      (queue_present && !saved_response_error) || resident_hit,
      merge_error(resident_hit,1'b0,saved_response_error),
      queue_present || resident_hit,
      merge_data(resident_hit,selected_data,saved_response_data),resident_hit,committed_read};
'''


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def models(source):
    first=source.rindex('  always_comb begin',0,source.index("    read_result_consumed = 1'b0;"))
    last=source.index('  end else begin : g_single_response',first)
    block=source[first:last]+'  end\n'
    actual='''
  logic rsp_valid,rsp_error,rsp_success,rsp_failure,response_push;
  logic read_result_consumed;
  logic [READ_WIDTH-1:0] rsp_data;
'''+block+'''
  assign observed={response_push,rsp_failure,rsp_success,rsp_error,rsp_valid,
      rsp_data,read_result_valid,read_result_consumed};
'''
    return '\n'.join(f'module {name} #({PARAMS})({PORTS},output logic[READ_WIDTH+6:0] observed);\n'+body+'\nendmodule\n'
                     for name,body in [('current',actual),('reference',REFERENCE)])


def bench(depth,ways,width):
    total=sum(size(depth,ways,width) for _,_,size in FIELDS)
    declarations='\n'.join('logic '+decl+' '+name+';' for name,decl,_ in FIELDS)
    return f'''`timescale 1ns/1ps
module tb;
localparam integer DEMAND_DEPTH={depth},WAYS={ways},READ_WIDTH={width};
localparam integer DQ_CW=$clog2(DEMAND_DEPTH+1),WI=WAYS==1?1:$clog2(WAYS),W={total};
{declarations}
logic[W-1:0] stimulus;
logic[READ_WIDTH+6:0] actual,expected;
int unsigned random_state=32'h60b47e29;
integer checks=0,hits=0,spills=0,consumed=0;
integer coverage[W][4];
current #(.DEMAND_DEPTH(DEMAND_DEPTH),.WAYS(WAYS),.READ_WIDTH(READ_WIDTH)) u_cur({CONNECT},.observed(actual));
reference #(.DEMAND_DEPTH(DEMAND_DEPTH),.WAYS(WAYS),.READ_WIDTH(READ_WIDTH)) u_ref({CONNECT},.observed(expected));
function automatic int unsigned next_random();
 random_state^=random_state<<13;random_state^=random_state>>17;random_state^=random_state<<5;
 return random_state;
endfunction
function automatic logic value4(input integer v);
 case(v)0:value4=0;1:value4=1;2:value4=1'bx;default:value4=1'bz;endcase
endfunction
task automatic prepare(input integer kind);
 for(integer bit_index=0;bit_index<W;bit_index+=32)stimulus=(stimulus<<32)|W'(next_random());
 {{{NAMES}}}=stimulus;
 if(kind<4)begin
   read_result_valid=1;response_count=0;read_result_way=0;
   rsp_ready=kind[0];core_rsp_valid=1;core_rsp_ready=1;
   if(kind[1])begin response_count=1;read_result_valid=0;end
 end
 stimulus={{{NAMES}}};
endtask
task automatic check;
 {{{NAMES}}}=stimulus;
 #1;
 if(actual!==expected)$fatal(1,"read result case=%0d actual=%h expected=%h",checks,actual,expected);
 for(integer bit_index=0;bit_index<W;bit_index++)begin
  case(stimulus[bit_index])
   1'b0:coverage[bit_index][0]++;1'b1:coverage[bit_index][1]++;
   1'bx:coverage[bit_index][2]++;1'bz:coverage[bit_index][3]++;
  endcase
 end
 if(u_cur.read_result_valid===1'b1)hits++;
 if(u_cur.read_result_valid===1'b1 && u_cur.response_push===1'b1)spills++;
 if(u_cur.read_result_consumed===1'b1)consumed++;
 checks++;
endtask
initial begin
 if($bits({{{NAMES}}})!=W || $bits(actual)!=READ_WIDTH+7)$fatal(1,"explicit stimulus width");
 for(integer b=0;b<W;b++)for(integer s=0;s<4;s++)coverage[b][s]=0;
 for(integer kind=0;kind<6;kind++)for(integer b=0;b<W;b++)for(integer s=0;s<4;s++)begin
  prepare(kind);stimulus[b]=value4(s);check();
 end
 for(integer sample=0;sample<32768;sample++)begin
  prepare(sample%6);
  for(integer b=0;b<W;b++)if((next_random()&15)==0)stimulus[b]=value4(2+(next_random()&1));
  check();
 end
 for(integer b=0;b<W;b++)for(integer s=0;s<4;s++)if(coverage[b][s]==0)$fatal(1,"input state coverage");
 if(hits==0 || spills==0 || consumed==0)$fatal(1,"read result event coverage");
 $display("CACHE_READ_RESULT_RETURN_PASS checks=%0d width=%0d payload=%0d hits=%0d spills=%0d consumed=%0d",checks,W,READ_WIDTH,hits,spills,consumed);
 $finish;
end
endmodule
'''


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path,required=True)
    args=parser.parse_args();out=args.out.resolve();out.mkdir(parents=True,exist_ok=True)
    source=ROOT/'rtl/npu/dma/cache/conv_cache_request_path.sv';source_hash=digest(source)
    model=out/'models.sv';model.write_text(models(source.read_text()))
    resolver=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies']
    sources=resolver([model],ROOT)
    hashes={str(path):digest(path) for path in sources};results=[]
    for depth,ways,width in [(2,1,32),(2,2,64),(4,2,128)]:
        tb=out/f'tb_{depth}_{ways}_{width}.sv';tb.write_text(bench(depth,ways,width))
        proof=out/f'proof_{depth}_{ways}_{width}.sv'
        proof.write_text(f'module proof #({PARAMS})({PORTS},output logic equivalent);\n'+
            'logic[READ_WIDTH+6:0] actual,expected;\n'+
            f'current #(.DEMAND_DEPTH(DEMAND_DEPTH),.WAYS(WAYS),.READ_WIDTH(READ_WIDTH)) u_cur({CONNECT},.observed(actual));\n'+
            f'reference #(.DEMAND_DEPTH(DEMAND_DEPTH),.WAYS(WAYS),.READ_WIDTH(READ_WIDTH)) u_ref({CONNECT},.observed(expected));\n'+
            'assign equivalent=actual==expected;\nendmodule\n')
        for mode,flags in [('generic',['-USYNTHESIS','-UXILINX_FPGA']),('fpga',['-DSYNTHESIS=1','-DXILINX_FPGA=1'])]:
            name=f'{mode}_{depth}_{ways}_{width}';script=out/(name+'.ys');log=out/(name+'.log')
            options=flags+[f'-GDEMAND_DEPTH={depth}',f'-GWAYS={ways}',f'-GREAD_WIDTH={width}',*map(str,sources),str(proof)]
            script.write_text('read_slang --top proof '+shlex.join(options)+'\nsetattr -mod -unset keep_hierarchy\nsetattr -unset keep_hierarchy\nprep -top proof -flatten\nopt -full\nsat -verify -prove equivalent 1\n')
            with log.open('w') as stream:
                subprocess.run([sys.executable,str(ROOT/'scripts/fpga/open_fpga_synth.py'),'--worker',str(script)],stdout=stream,stderr=subprocess.STDOUT,check=True)
            binary=out/(name+'.vvp')
            compiler_flags=flags if mode=='fpga' else []
            with (out/(name+'_compile.log')).open('w') as stream:
                subprocess.run(['iverilog','-g2012','-s','tb','-o',str(binary),*compiler_flags,*map(str,sources),str(tb)],stdout=stream,stderr=subprocess.STDOUT,check=True)
            result=subprocess.run(['vvp',str(binary)],capture_output=True,text=True,check=True)
            simlog=out/(name+'_four_state.log');simlog.write_text(result.stdout)
            values={k:int(v) for k,v in re.findall(r'(\w+)=(\d+)',result.stdout)}
            assert values['width']==sum(size(depth,ways,width) for _,_,size in FIELDS)
            results.append(dict(mode=mode,depth=depth,ways=ways,read_width=width,formal_passed=True,
                four_state_checks=values['checks'],coverage=values,log_sha256=digest(log),four_state_log_sha256=digest(simlog)))
            print(json.dumps(results[-1]),flush=True)
    assert digest(source)==source_hash and all(digest(path)==value for path,value in hashes.items())
    (out/'summary.json').write_text(json.dumps(dict(passed=True,input_constraints=[],
        all_input_bits_cover_0_1_x_z=True,source_sha256={str(source):source_hash,**hashes},cases=results),indent=2)+'\n')


if __name__=='__main__':main()
