#!/usr/bin/env python3
"""通过顺序响应队列检查完整请求流水级的字段归属、背压与预约周期。"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re
import runpy
import subprocess

ROOT = Path(__file__).resolve().parents[2]


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    rtl = ROOT / 'rtl/npu/conv/conv_im2col_request_pipeline.sv'
    header = rtl.read_text().split(');', 1)[0]
    inputs = re.findall(r'^\s*input wire (.*?)\s+(\w+),?\s*//', header, re.M)
    outputs = re.findall(r'^\s*output (.*?)\s+(\w+),?\s*//', header, re.M)
    assert len(inputs) == 41 and len(outputs) == 14
    declarations = '\n'.join(kind + ' ' + name + ';' for kind, name in inputs
                             if name not in ('i_clk', 'i_rst_n'))
    declarations += '\n' + '\n'.join('wire ' + kind + ' ' + name + ';' for kind, name in outputs)
    connections = ','.join('.' + name + '(' + name + ')' for _, name in inputs + outputs
                           if name not in ('i_clk', 'i_rst_n'))
    initialize = '\n'.join(name + "='0;" for _, name in inputs if name not in ('i_clk', 'i_rst_n'))
    bench = out / 'tb.sv'
    bench.write_text('''// 用有序响应队列检查保存请求的完整字段及下一项读取的归属。
module tb;
parameter bit p_future=1'b1;
parameter integer p_word_shift=4;
localparam integer p_size=16,p_count_width=5,p_response_depth=2;
logic clk=0,rst_n=0;
''' + declarations + '''
conv_im2col_request_pipeline #(.p_size(p_size),.p_word_shift(p_word_shift),
 .p_response_depth(2),.p_registered(1'b1),.p_lookahead(1'b1),.p_future_request(p_future)) dut(
 .i_clk(clk),.i_rst_n(rst_n),''' + connections + ''');
integer queue_item[0:255],queue_due[0:255];
integer head,tail,accepted,consumed,current,cycle,policy,next_item;
integer captures,simultaneous,stalled_requests,held_responses;
bit fetching,advance,accept_cache,next_fetch;
integer rng;
function automatic integer random_word;
 rng=rng^(rng<<13);rng=rng^(rng>>17);rng=rng^(rng<<5);return rng;
endfunction
function automatic logic [31:0] address(input integer item);
 return 32'h12000000+32'(item*24+item%3);
endfunction
function automatic logic [31:0] pixel(input integer item);
 return 32'h80abcdef^32'(item*65);
endfunction
task automatic prepare(input integer item);
 i_address=address(item);i_pixel=pixel(item);
 i_short_pixel=1'(item);i_index_shift=5'(item%6);
 i_index_reference=i_short_pixel ? i_pixel>>i_index_shift : i_pixel;
 i_index_valid=1'b1;i_geometry=1'(item>>1);i_event_first=1'(item>>2);
 i_epoch=32'(item*100+42);i_y=16'(item*3+6);i_progress=32'(item*53+99);
endtask
task automatic inspect_request;
 logic [31:0] expected_index;
 if(accepted>=96)$fatal(1,"extra request policy=%0d",policy);
 expected_index=1'(accepted) ? pixel(accepted)>>(accepted%6) : pixel(accepted);
 if(o_address!==address(accepted) || o_index!==expected_index ||
    o_index_valid!==1'b1 || o_geometry!==1'(accepted>>1) ||
    o_event_first!==1'(accepted>>2) || o_epoch!==32'(accepted*100+42) ||
    o_y!==16'(accepted*3+6) || o_progress!==32'(accepted*53+99))
  $fatal(1,"request fields policy=%0d cycle=%0d item=%0d address=%h expected=%h",policy,cycle,accepted,o_address,address(accepted));
 queue_item[tail]=accepted;
 queue_due[tail]=cycle+(policy==1 ? 1 : (random_word()&7));
 tail++;accepted++;
endtask
initial begin
''' + initialize + '''
 for(policy=0;policy<3;policy++)begin
  clk=0;rst_n=0;i_configure=0;i_error=0;i_response_failure=0;i_tile_commit=0;
  i_configuration='0;i_configuration.input_c=3;i_configuration.group_c=3;
  i_configuration.input_w=64;i_configuration.output_w=32;i_configuration.stride_w=2;
  i_cancel=0;i_stream=1;i_row_eligible=0;i_row_wrap=0;i_narrow=0;i_past_active=0;
  i_rows=16;i_columns=16;i_active_columns=16;i_request_valid=0;i_cache_ready=0;
  i_wait=0;i_future=0;i_advance=0;
  #2;clk=1;#2;clk=0;rst_n=1;
  head=0;tail=0;accepted=0;consumed=0;current=0;fetching=1;cycle=0;
  captures=0;simultaneous=0;stalled_requests=0;held_responses=0;
  rng=32'h652af417;
  // 描述符提交时首字已在响应队列，覆盖当前响应与下一项保存同拍的情形。
  if(policy==2)begin queue_item[0]=0;queue_due[0]=0;tail=1;accepted=1;fetching=0;end
  while(consumed<96 && cycle<5000)begin
   clk=0;
   i_cache_ready=policy==1 || (random_word()&3)!=0;
   advance=!fetching && head<tail && queue_due[head]<=cycle &&
      (policy==1 || (random_word()&3)!=0);
   i_wait=!fetching;i_future=!fetching && current<95;i_advance=advance;
   i_request_valid=fetching || (advance && current<95);
   next_item=fetching ? current : current+1;
   prepare(next_item);
   #2;
   accept_cache=o_cache_valid && i_cache_ready;
   next_fetch=fetching;
   if(fetching && o_request_ready)next_fetch=0;
   if(advance)begin
    if(queue_item[head]!=current)$fatal(1,"response order");
    head++;consumed++;
    next_fetch=current<95 && !o_request_ready;
   end
   if(accept_cache)inspect_request();
   if(dut.future_issue && dut.capture_ready)begin
    captures++;if(advance)simultaneous++;
   end
   if(o_cache_valid && !i_cache_ready)stalled_requests++;
   if(head<tail && queue_due[head]<=cycle && !advance)held_responses++;
   clk=1;#2;
   if(advance)current++;
   fetching=next_fetch;cycle++;
  end
  if(consumed!=96 || accepted!=96 || head!=tail || o_pending)
   $fatal(1,"completion policy=%0d consumed=%0d accepted=%0d pending=%b",policy,consumed,accepted,o_pending);
  if(p_future && captures==0)$fatal(1,"future request coverage");
  if(p_future && policy==2 && simultaneous==0)$fatal(1,"simultaneous response coverage");
  $display("FUTURE_PROTOCOL_PASS policy=%0d cycles=%0d accepted=%0d captures=%0d simultaneous=%0d request_stalls=%0d response_holds=%0d",policy,cycle,accepted,captures,simultaneous,stalled_requests,held_responses);
 end
 $finish;
end
endmodule
''')
    resolver = runpy.run_path(str(ROOT / 'scripts/rtl/source_files.py'))
    sources = resolver['with_dependencies']([ROOT / 'rtl/npu/conv/im2col/conv_im2col_pkg.sv', rtl, bench], ROOT)
    hashes = {str(path.relative_to(ROOT)): digest(path) for path in sources if path.is_relative_to(ROOT)}
    results = []
    for shift in (3, 4):
        for enabled in (0, 1):
            name = f'shift{shift}_future{enabled}'
            binary, log = out / (name + '.vvp'), out / (name + '.log')
            with log.open('w') as stream:
                subprocess.run(['iverilog', '-g2012', '-s', 'tb', f'-Ptb.p_future={enabled}',
                    f'-Ptb.p_word_shift={shift}', '-o', str(binary), *map(str, sources)],
                    stdout=stream, stderr=subprocess.STDOUT, check=True, timeout=120)
                subprocess.run(['vvp', str(binary)], stdout=stream, stderr=subprocess.STDOUT, check=True, timeout=120)
            lines = [line for line in log.read_text().splitlines() if line.startswith('FUTURE_PROTOCOL_PASS')]
            assert len(lines) == 3
            results.append(dict(word_shift=shift, enabled=enabled, passed=True, scenarios=lines,
                                log_sha256=digest(log)))
    assert hashes == {name: digest(ROOT / name) for name in hashes}
    report = dict(passed=True, cases=results, source_sha256=hashes,
                  scope='完整请求流水级、顺序响应、所有请求字段、随机背压和已准备首字')
    (out / 'summary.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
    print('FUTURE_PROTOCOL_PASS cases=12', flush=True)


if __name__ == '__main__':
    main()
