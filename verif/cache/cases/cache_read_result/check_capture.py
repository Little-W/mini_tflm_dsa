#!/usr/bin/env python3
"""逐位验证完整标签比较、接收资格及同步读取状态的二态与四态语义。"""
from __future__ import annotations
import argparse,hashlib,json,re,runpy,shlex,subprocess,sys
from pathlib import Path
ROOT=Path(__file__).resolve().parents[2]
FIELDS=[('rst_n','',1),('cfg_valid','',1),('cfg_ready','',1),('request_push','',1),
 ('fg_state','[1:0]',2),('bypass_q','',1),('incoming_range','',1),('preview_source_select','',1),
 ('request_count','[DQ_CW-1:0]','DQ'),('queued_read_fire','',1),('response_count','[DQ_CW-1:0]','DQ'),
 ('response_pop','',1),('response_push','',1),('read_result_consumed','',1),('ram_wen','',1),('input_conflict_results','[1:0][1:0]',4),
 ('metadata_enable','',1),('metadata_fill_good','',1),('fill_set','[SI-1:0]','SI'),
 ('fill_way','[WI-1:0]','WI'),('fill_state','[1:0]',2),
 ('i_request_tag_raw','[WAYS-1:0][31:LB]','TAG'),('i_request_valid_raw','[WAYS-1:0]','WAYS'),
 ('incoming_address','[31:0]',32),('incoming_set','[SI-1:0]','SI')]
PORTS=',\n'.join('input logic '+decl+' '+name for name,decl,_ in FIELDS)
CONNECT=','.join('.'+name+'('+name+')' for name,_,_ in FIELDS)
NAMES=','.join(name for name,_,_ in FIELDS)
PARAMS='parameter integer WAYS=2,SI=4,LB=7,DEMAND_DEPTH=2,WI=WAYS==1?1:$clog2(WAYS),DQ_CW=$clog2(DEMAND_DEPTH+1)'
REFERENCE=r'''
  logic [WAYS-1:0] hits;
  logic [WI-1:0] selected_way;
  logic input_source,ordered,storage_available;
  always_comb begin
    hits='0;
    selected_way='0;
    for(integer way=0;way<WAYS;way++)begin
      hits[way]=i_request_valid_raw[way] &&
          i_request_tag_raw[way]==incoming_address[31:LB] &&
          !(fill_state!=0 && fill_way==WI'(way) && incoming_set==fill_set);
      if(hits[way])selected_way=WI'(way);
    end
    input_source=!preview_source_select &&
        (request_count==0 || (request_count==1 && queued_read_fire));
    ordered=(response_count==0 || (response_count==1 && response_pop)) &&
        !response_push && (request_count==0 || read_result_consumed);
    storage_available=!(ram_wen && input_conflict_results[0][0]) &&
        !(metadata_enable && metadata_fill_good && incoming_set==fill_set);
    read_result_capture=1'b0;
    if(request_push && fg_state==0 && !bypass_q && incoming_range &&
       input_source && ordered && storage_available && (|hits))read_result_capture=1'b1;
  end
  always_ff @(posedge clk or negedge rst_n)begin
    if(!rst_n)read_result_valid<=1'b0;
    else if(cfg_valid && cfg_ready)read_result_valid<=1'b0;
    else read_result_valid<=read_result_capture;
  end
  always_ff @(posedge clk)read_result_way<=selected_way;
'''

def digest(p):return hashlib.sha256(Path(p).read_bytes()).hexdigest()

def models(source):
 first=source.index('  if (DEMAND_DEPTH > 1 && p_preview_request) begin : g_read_result')
 last=source.index('  // 标签与请求字段共用原查询边沿',first)
 block=source[first:last]
 header=f'''module {{name}} #({PARAMS})(input logic clk,{PORTS},
 output logic read_result_capture,read_result_valid,output logic[WI-1:0] read_result_way);
'''
 actual='''localparam bit p_preview_request=1;
 localparam logic[1:0] FG_IDLE=0,F_IDLE=0;
 typedef struct packed {logic[31:0] address;logic[SI-1:0] set_index;} request_t;
 request_t incoming_request;
 assign incoming_request={incoming_address,incoming_set};
'''+block
 return header.format(name='current')+actual+'endmodule\n'+header.format(name='reference')+REFERENCE+'endmodule\n'

def bench(ways,si,lb,depth):
 dims={'SI':si,'WI':max(1,(ways-1).bit_length()),'DQ':depth.bit_length(),'TAG':ways*(32-lb),'WAYS':ways}
 width=sum(size if isinstance(size,int) else dims[size] for _,_,size in FIELDS)
 decl='\n'.join('logic '+kind+' '+name+';' for name,kind,_ in FIELDS)
 return f'''`timescale 1ns/1ps
module tb;
localparam integer WAYS={ways},SI={si},LB={lb},DEMAND_DEPTH={depth},WI={dims['WI']},DQ_CW={dims['DQ']},W={width};
logic clk=0;
{decl}
logic[W-1:0] stimulus;
logic capture_actual,valid_actual,capture_expected,valid_expected;
logic[WI-1:0] way_actual,way_expected;
int unsigned random_state=32'h745bc218;
integer checks=0,captures=0,clears=0,coverage[W][4];
current #(.WAYS(WAYS),.SI(SI),.LB(LB),.DEMAND_DEPTH(DEMAND_DEPTH)) u_cur(.clk(clk),{CONNECT},
 .read_result_capture(capture_actual),.read_result_valid(valid_actual),.read_result_way(way_actual));
reference #(.WAYS(WAYS),.SI(SI),.LB(LB),.DEMAND_DEPTH(DEMAND_DEPTH)) u_ref(.clk(clk),{CONNECT},
 .read_result_capture(capture_expected),.read_result_valid(valid_expected),.read_result_way(way_expected));
function automatic int unsigned random_next();
 random_state^=random_state<<13;random_state^=random_state>>17;random_state^=random_state<<5;return random_state;
endfunction
function automatic logic value4(input integer n);
 case(n)0:value4=0;1:value4=1;2:value4=1'bx;default:value4=1'bz;endcase
endfunction
task automatic prepare(input integer kind);
 for(integer b=0;b<W;b+=32)stimulus=(stimulus<<32)|W'(random_next());
 {{{NAMES}}}=stimulus;
 if(kind<4)begin
  rst_n=1;cfg_valid=0;cfg_ready=1;request_push=1;fg_state=0;bypass_q=0;incoming_range=1;
  preview_source_select=0;request_count=0;queued_read_fire=0;response_count=0;
  response_pop=0;response_push=0;read_result_consumed=0;ram_wen=0;metadata_enable=1;metadata_fill_good=0;fill_state=0;
  for(integer way=0;way<WAYS;way++)i_request_tag_raw[way]=incoming_address[31:LB];
  i_request_valid_raw='1;
  if(kind==1)begin request_count=1;queued_read_fire=1;read_result_consumed=1;end
  if(kind==2)begin cfg_valid=1;end
  if(kind==3)begin fill_state=2;fill_set=incoming_set;fill_way=0;end
 end
 stimulus={{{NAMES}}};
endtask
task automatic check;
 {{{NAMES}}}=stimulus;
 #1;
 if(capture_actual!==capture_expected)$fatal(1,"capture qualification case=%0d",checks);
 if(capture_actual===1'b1)captures++;
 if((cfg_valid && cfg_ready)===1'b1)clears++;
 clk=1;#1;
 if({{valid_actual,way_actual}}!=={{valid_expected,way_expected}})$fatal(1,"capture state case=%0d",checks);
 clk=0;#1;
 for(integer b=0;b<W;b++)case(stimulus[b])
  1'b0:coverage[b][0]++;1'b1:coverage[b][1]++;1'bx:coverage[b][2]++;1'bz:coverage[b][3]++;
 endcase
 checks++;
endtask
initial begin
 if($bits({{{NAMES}}})!=W)$fatal(1,"explicit capture stimulus width");
 for(integer b=0;b<W;b++)for(integer v=0;v<4;v++)coverage[b][v]=0;
 rst_n=0;cfg_valid=0;cfg_ready=0;request_push=0;#1;clk=1;#1;clk=0;#1;
 for(integer kind=0;kind<6;kind++)for(integer b=0;b<W;b++)for(integer v=0;v<4;v++)begin
  prepare(kind);stimulus[b]=value4(v);check();
 end
 for(integer sample=0;sample<16384;sample++)begin
  prepare(sample%6);
  for(integer b=0;b<W;b++)if((random_next()&15)==0)stimulus[b]=value4(2+(random_next()&1));
  check();
 end
 for(integer b=0;b<W;b++)for(integer v=0;v<4;v++)if(coverage[b][v]==0)$fatal(1,"capture input state coverage");
 if(captures==0 || clears==0)$fatal(1,"capture event coverage");
 $display("CACHE_READ_CAPTURE_PASS checks=%0d width=%0d captures=%0d clears=%0d",checks,W,captures,clears);$finish;
end
endmodule
'''

def main():
 parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('--out',type=Path,required=True)
 args=parser.parse_args();out=args.out.resolve();out.mkdir(parents=True,exist_ok=True)
 source=ROOT/'rtl/npu/dma/cache/conv_cache_request_path.sv';source_hash=digest(source)
 generated=out/'models.sv';generated.write_text(models(source.read_text()))
 resolve=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies'];sources=resolve([generated],ROOT)
 source_hashes={str(p):digest(p) for p in sources};results=[]
 for ways,si,lb,depth in [(1,1,3,2),(2,4,7,2),(2,8,7,4)]:
  tb=out/f'tb_{ways}_{si}_{lb}_{depth}.sv';tb.write_text(bench(ways,si,lb,depth))
  for mode,flags in [('generic',['-USYNTHESIS','-UXILINX_FPGA']),('fpga',['-DSYNTHESIS=1','-DXILINX_FPGA=1'])]:
   name=f'{mode}_{ways}_{si}_{lb}_{depth}';script=out/(name+'.ys');log=out/(name+'.log')
   options=flags+[f'-GWAYS={ways}',f'-GSI={si}',f'-GLB={lb}',f'-GDEMAND_DEPTH={depth}']+list(map(str,sources));commands=[]
   for label in ['reference','current']:
    commands+=['read_slang --top '+label+' '+shlex.join(options),
     'setattr -mod -unset keep_hierarchy','setattr -unset keep_hierarchy','prep -top '+label+' -flatten','async2sync','opt -full','design -stash '+label]
   commands+=['design -copy-from reference -as reference reference','design -copy-from current -as current current',
    'equiv_make reference current proof','hierarchy -top proof','equiv_simple -seq 1','equiv_induct -seq 2','equiv_status -assert']
   script.write_text('\n'.join(commands)+'\n')
   with log.open('w') as stream:subprocess.run([sys.executable,ROOT/'scripts/fpga/open_fpga_synth.py','--worker',script],stdout=stream,stderr=subprocess.STDOUT,check=True)
   binary=out/(name+'.vvp');compiler_flags=flags if mode=='fpga' else []
   with (out/(name+'_compile.log')).open('w') as stream:subprocess.run(['iverilog','-g2012','-s','tb','-o',binary,*compiler_flags,*sources,tb],stdout=stream,stderr=subprocess.STDOUT,check=True)
   result=subprocess.run(['vvp',binary],capture_output=True,text=True,check=True);simlog=out/(name+'_four_state.log');simlog.write_text(result.stdout)
   values={k:int(v) for k,v in re.findall(r'(\w+)=(\d+)',result.stdout)}
   results.append(dict(mode=mode,ways=ways,set_width=si,line_shift=lb,depth=depth,formal_passed=True,
    four_state_checks=values['checks'],coverage=values,log_sha256=digest(log),four_state_log_sha256=digest(simlog)))
   print(json.dumps(results[-1]),flush=True)
 assert digest(source)==source_hash and all(digest(p)==value for p,value in source_hashes.items())
 (out/'summary.json').write_text(json.dumps(dict(passed=True,input_constraints=[],compared='all state and outputs',
  all_input_bits_cover_0_1_x_z=True,source_sha256={str(source):source_hash,**source_hashes},cases=results),indent=2)+'\n')

if __name__=='__main__':main()
