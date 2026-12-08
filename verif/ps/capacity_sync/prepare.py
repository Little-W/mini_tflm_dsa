#!/usr/bin/env python3
import os
import re
import sys
from pathlib import Path
root=Path(os.environ['PS_CAPACITY_ROOT'])
out=Path(__file__).resolve().parent
ref=root/'rtl/npu/ps_compact/ps_frame_store.sv'
header=ref.read_text().split(') (',1)[1].split('\n);',1)[0]
header=re.sub(r'/\*.*?\*/|//[^\n]*','',header,flags=re.S)
parts=[];depth=0;start=0
for i,c in enumerate(header):
    if c in '([{':depth+=1
    elif c in ')]}':depth-=1
    elif c==',' and depth==0:parts.append(header[start:i]);start=i+1
parts.append(header[start:])
ports=[]
for part in parts:
    part=re.split(r'(?<![<>=!])=(?!=)',part,maxsplit=1)[0].strip()
    match=re.fullmatch(r'(input|output)\s+(?:wire|reg|logic)\s*((?:\[[^\]]+\]\s*)*)(\w+)\s*((?:\[[^\]]+\]\s*)*)',part,flags=re.S)
    if not match:raise RuntimeError('unparsed '+part)
    ports.append(match.groups())
lines=['''`timescale 1ns/1ps
module tb_capacity;
localparam int MAX_FRAME_ROWS=256, FRAME_COUNT=16, POOL_BYTES=49152, BANK_BYTES=8192, RAM_ADDR_BITS=12;
''']
for direction,width,name,dims in ports:
    if direction=='input':lines.append(f'logic {width} {name} {dims};\n')
    else:lines.append(f'wire {width} ref_{name} {dims};wire {width} new_{name} {dims};\n')
params='''#(.MAX_FRAME_ROWS(MAX_FRAME_ROWS),.FRAME_COUNT(FRAME_COUNT),.POOL_BYTES(POOL_BYTES),
    .BANK_BYTES(BANK_BYTES),.EXTERNAL_RAM(1),.p_fixed_ps_channels(1),.DIRECTORY_ROWS(1024),.RAM_ADDR_BITS(RAM_ADDR_BITS))'''
for module,instance,prefix in [('ps_frame_store','ref_dut','ref_'),('ps_frame_store_candidate','new_dut','new_')]:
    lines.append(f'{module} {params} {instance} (\n')
    lines.append(',\n'.join(f'.{name}({prefix+name if direction=="output" else name})' for direction,_,name,_ in ports))
    lines.append('\n);\n')
lines.append('''
int configured=0,checked=0,resets=0,accepts=0,stalls=0,frame_sent=0,capacity_requests=0;
always #5 clk=~clk;
task automatic check_outputs;
''')
for direction,_,name,dims in ports:
    if direction!='output':continue
    if dims:
        d=re.fullmatch(r'\[([^\]]+)\]',dims).group(1)
        a,b=d.split(':') if ':' in d else ('0',f'({d})-1')
        lines.append(f'for (int k={a};k<=({b});k++) if(ref_{name}[k] !== new_{name}[k]) $fatal(1,"MISMATCH {name}");\n')
    else:lines.append(f'if(ref_{name} !== new_{name}) $fatal(1,"MISMATCH {name}");\n')
lines.append('''endtask
initial begin
 clk=0;rst_n=0;cfg_valid=0;cfg_pool_bank_words=512;cfg_pool_bank_count=6;cfg_directory_stride=256;
 frame_request=0;frame_accept=0;frame_accept_permit=1;frame_id=0;frame_rows=1;frame_reserve_rows=1;
 frame_word_cap=4;frame_init=1;frame_final=1;force_raw_i=1;write_valid=0;write_data=0;
 write_frame_end=0;replay_trigger=0;for(int k=0;k<4;k++) ram_read_data[k]=0;
 for(int cycle=0;cycle<120000;cycle++) begin
   @(negedge clk);
   rst_n=(cycle>2 && cycle%503!=0);cfg_valid=(cycle%503==5);
   if(cycle%503==4) begin
     cfg_pool_bank_words=$urandom_range(256,512);cfg_pool_bank_count=$urandom_range(4,6);
     cfg_directory_stride=$urandom_range(16,32);
   end
   if(cycle%503==0)frame_sent=0;
   if(cycle%503==8)frame_id=4'($urandom);
   frame_rows=1;frame_reserve_rows=1;frame_word_cap=4;frame_init=1;frame_final=1'((cycle/503)%2);
   frame_request=(cycle%503>8) && !frame_sent;frame_accept_permit=(cycle%11!=0);
   frame_accept=0;
   write_valid=ref_dut.command_accepted && !ref_dut.input_ended;write_frame_end=0;replay_trigger=0;
   force_raw_i=1'($urandom);
   for(int k=0;k<4;k++)ram_read_data[k]={$urandom,$urandom,$urandom,$urandom};
   for(int k=0;k<16;k++)write_data[k*32+:32]=$urandom;
   #1;write_frame_end=write_valid && (ref_dut.frame_final_q || ref_dut.capture_length_match);
   frame_accept=frame_request && ref_frame_ready && frame_accept_permit && (cycle%5==0);
   #1;check_outputs();
   if(rst_n && ref_dut.configuration_pending) configured++;
   if(rst_n && ref_dut.configuration_ready) begin
     if(ref_dut.selected_available_rows !== new_dut.selected_available_rows)
       $fatal(1,"CAPACITY_MISMATCH frame=%0d",frame_id);
     checked++;
   end
   if(frame_accept)begin accepts++;frame_sent=1;end
   if(frame_request && !frame_final)capacity_requests++;
   if(frame_request && !ref_frame_ready)stalls++;
   if(!rst_n)resets++;
   @(posedge clk);#1;check_outputs();
 end
 if(configured<50 || checked<1000 || resets<10 || stalls<100 || accepts<60 || capacity_requests<100) $fatal(1,"INSUFFICIENT_COVERAGE config=%0d check=%0d reset=%0d stall=%0d accepts=%0d",configured,checked,resets,stalls,accepts);
 $display("PS_CAPACITY_COMPARE_PASS cycles=120000 configured=%0d capacity_checks=%0d resets=%0d accepts=%0d stalls=%0d capacity_requests=%0d",configured,checked,resets,accepts,stalls,capacity_requests);
 $finish;
end
endmodule
''')
(out/'tb_capacity.sv').write_text(''.join(lines))
sys.path.insert(0,str(root/'scripts/rtl'))
from source_files import with_dependencies
sources=with_dependencies([ref,out/'candidate.sv',out/'tb_capacity.sv'],root)
(out/'sources.txt').write_text(''.join(str(p)+'\n' for p in sources))
print('outputs',sum(p[0]=='output' for p in ports),'sources',len(sources))
