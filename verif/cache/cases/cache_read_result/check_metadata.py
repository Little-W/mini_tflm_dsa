#!/usr/bin/env python3
"""比较真实元数据模块的正式输入标签端口与独立存储参考。"""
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
    ('rst_n', '', 1), ('enable', '', 1), ('clearing', '', 1),
    ('fill', '', 1), ('good', '', 1), ('selected', '', 1), ('bypass', '', 1),
    ('clear_set', '[SI-1:0]', 'SI'), ('fill_set', '[SI-1:0]', 'SI'),
    ('request_set', '[SI-1:0]', 'SI'), ('fill_tag', '[31:LB]', 'TAG'),
]
PORTS = ',\n'.join('input logic '+decl+' '+name for name, decl, _ in FIELDS)
CONNECT = ','.join('.'+name+'('+name+')' for name, _, _ in FIELDS)
NAMES = ','.join(name for name, _, _ in FIELDS)
PARAMS = 'parameter integer SETS=16,SI=$clog2(SETS),LB=7,DEPTH=2'
ACTUAL = r'''
  conv_cache_metadata_way #(.p_sets(SETS),.p_set_width(SI),.p_line_shift(LB),
      .p_demand_depth(DEPTH),.p_preview_request(1'b1)) u_metadata (
    .clk(clk),.rst_n(rst_n),.i_cfg_accept(1'b0),.i_configured(1'b1),
    .i_clearing(clearing),.i_bypass(bypass),.i_windowed(1'b1),
    .i_metadata_enable(enable),.i_metadata_fill(fill),.i_metadata_fill_good(good),
    .i_metadata_hit(1'b0),.i_fill_active(1'b0),.i_fill_selected(selected),
    .i_hit_selected(1'b0),.i_clear_set(clear_set),.i_fill_set(fill_set),
    .i_lookup_set('0),.i_candidate_set('0),.i_read_set('0),.i_offer_tag_set('0),
    .i_lookup_snapshot_set('0),.i_lookup_candidate_set('0),
    .i_lookup_input_set({{SI{1'b0}},request_set}),.i_lookup_candidate_select('0),
    .i_lookup_preview_selected(1'b0),.i_lookup_saved_fill_match(1'b0),
    .i_fill_tag(fill_tag),.i_hint_tag('0),.i_fill_epoch('0),.i_hit_epoch('0),
    .i_fill_rank('0),.i_hit_rank('0),.i_hint_rank('0),.i_hint_resolved(1'b0),
    .i_hint_valid(1'b0),.i_select_stage_valid(1'b1),
`ifndef SYNTHESIS
    .i_lookup_unknown(1'b0),
`endif
    .o_request_tag_raw(request_tag),.o_request_valid_raw(request_valid)
  );
'''
REFERENCE = r'''
  logic tag_write,valid_write;
  logic [SI-1:0] valid_address;
  logic [0:0] valid_data,stored_valid;
  assign tag_write=enable && good && selected;
  assign valid_write=rst_n && enable && (clearing || (fill && selected));
  assign valid_address=clearing ? clear_set : fill_set;
  assign valid_data=!clearing && good && !bypass;
  regfile #(.p_data_width(32-LB),.p_depth(SETS),.p_addr_width(SI),
      .p_write_unit(32-LB),.p_read_ports(1),.p_sync_read(1'b0)) u_lookup_tags (
    .clk(clk),.i_wr_en(tag_write),.i_wr_addr(fill_set),.i_wr_data(fill_tag),
    .i_wr_mask(1'b1),.i_rd_en(1'b1),.i_rd_addr(request_set),.o_rd_data(request_tag)
  );
  regfile #(.p_data_width(1),.p_depth(SETS),.p_addr_width(SI),
      .p_write_unit(1),.p_read_ports(1),.p_sync_read(1'b0)) u_valid (
    .clk(clk),.i_wr_en(valid_write),.i_wr_addr(valid_address),.i_wr_data(valid_data),
    .i_wr_mask(1'b1),.i_rd_en(1'b1),.i_rd_addr(request_set),.o_rd_data(stored_valid)
  );
  assign request_valid=valid_write && valid_address==request_set ? valid_data[0] : stored_valid[0];
'''


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def models():
    header = f'module {{name}} #({PARAMS})(input logic clk,{PORTS},\n' + \
        'output logic [31:LB] request_tag,output logic request_valid);\n'
    return header.format(name='current') + ACTUAL + '\nendmodule\n' + \
        header.format(name='reference_metadata') + REFERENCE + '\nendmodule\n' + \
        header.format(name='reference') + \
        f'reference_metadata #(.SETS(SETS),.SI(SI),.LB(LB),.DEPTH(DEPTH)) u_metadata(.clk(clk),{CONNECT},' + \
        '.request_tag(request_tag),.request_valid(request_valid));\nendmodule\n'


def bench(sets, line_shift, depth):
    si = (sets-1).bit_length()
    dimensions = {'SI': si, 'TAG': 32-line_shift}
    width = sum(n if isinstance(n, int) else dimensions[n] for _, _, n in FIELDS)
    declarations = '\n'.join('logic '+decl+' '+name+';' for name, decl, _ in FIELDS)
    return f'''`timescale 1ns/1ps
module tb;
localparam integer SETS={sets},SI={si},LB={line_shift},DEPTH={depth},W={width};
logic clk=0;
{declarations}
logic[W-1:0] stimulus;
logic[31:LB] actual_tag,expected_tag;
logic actual_valid,expected_valid;
int unsigned random_state=32'h62c7b38e;
integer checks=0,writes=0,forwards=0,coverage[W][4];
current #(.SETS(SETS),.LB(LB),.DEPTH(DEPTH)) u_cur(.clk(clk),{CONNECT},
 .request_tag(actual_tag),.request_valid(actual_valid));
reference #(.SETS(SETS),.LB(LB),.DEPTH(DEPTH)) u_ref(.clk(clk),{CONNECT},
 .request_tag(expected_tag),.request_valid(expected_valid));
function automatic int unsigned next_random();
 random_state^=random_state<<13;random_state^=random_state>>17;random_state^=random_state<<5;
 return random_state;
endfunction
function automatic logic value4(input integer n);
 case(n)0:value4=0;1:value4=1;2:value4=1'bx;default:value4=1'bz;endcase
endfunction
task automatic compare;
 #1;
 if({{actual_tag,actual_valid}}!=={{expected_tag,expected_valid}})
   $fatal(1,"request metadata case=%0d",checks);
 checks++;
endtask
task automatic cycle;
 {{{NAMES}}}=stimulus;compare();clk=1;compare();clk=0;#1;
 if((enable && good && selected)===1'b1)writes++;
 if((rst_n && enable && (clearing || (fill && selected)) &&
     (clearing ? clear_set : fill_set)==request_set)===1'b1)forwards++;
 for(integer b=0;b<W;b++)case(stimulus[b])
  1'b0:coverage[b][0]++;1'b1:coverage[b][1]++;1'bx:coverage[b][2]++;1'bz:coverage[b][3]++;
 endcase
endtask
task automatic prepare(input integer kind);
 for(integer b=0;b<W;b+=32)stimulus=(stimulus<<32)|W'(next_random());
 {{{NAMES}}}=stimulus;
 if(kind<4)begin
   rst_n=1;enable=1;clearing=kind==1;fill=1;good=kind!=2;selected=1;bypass=kind==3;
   request_set=fill_set;clear_set=fill_set;
 end
 stimulus={{{NAMES}}};
endtask
initial begin
 if($bits({{{NAMES}}})!=W)$fatal(1,"metadata input width");
 for(integer b=0;b<W;b++)for(integer v=0;v<4;v++)coverage[b][v]=0;
 for(integer address=0;address<SETS;address++)begin
  prepare(0);fill_set=SI'(address);request_set=SI'(address);stimulus={{{NAMES}}};cycle();
 end
 for(integer kind=0;kind<6;kind++)for(integer b=0;b<W;b++)for(integer v=0;v<4;v++)begin
  prepare(kind);stimulus[b]=value4(v);cycle();
 end
 for(integer sample=0;sample<16384;sample++)begin
  prepare(sample%6);
  for(integer b=0;b<W;b++)if((next_random()&15)==0)stimulus[b]=value4(2+(next_random()&1));
  cycle();
 end
 for(integer b=0;b<W;b++)for(integer v=0;v<4;v++)if(coverage[b][v]==0)$fatal(1,"metadata input state coverage");
 if(writes==0 || forwards==0)$fatal(1,"metadata write coverage");
 $display("CACHE_REQUEST_METADATA_PASS checks=%0d width=%0d writes=%0d forwards=%0d",checks,W,writes,forwards);
 $finish;
end
endmodule
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    model = out/'models.sv'
    model.write_text(models())
    resolver = runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies']
    sources = resolver([model], ROOT)
    hashes = {str(path): digest(path) for path in sources}
    results = []
    for sets, line_shift, depth in [(2, 3, 2), (16, 7, 2), (256, 7, 4)]:
        tb = out/f'tb_{sets}_{depth}.sv'
        tb.write_text(bench(sets, line_shift, depth))
        for mode, flags in [('generic', ['-USYNTHESIS', '-UXILINX_FPGA']),
                            ('fpga', ['-DSYNTHESIS=1', '-DXILINX_FPGA=1'])]:
            name = f'{mode}_{sets}_{depth}'
            script, log = out/(name+'.ys'), out/(name+'.log')
            options = flags+[f'-GSETS={sets}', f'-GLB={line_shift}', f'-GDEPTH={depth}']+list(map(str, sources))
            commands = []
            for label in ['reference', 'current']:
                commands += ['read_slang --top '+label+' '+shlex.join(options),
                    'setattr -mod -unset keep_hierarchy', 'setattr -unset keep_hierarchy',
                    'prep -top '+label+' -flatten', 'memory_map', 'opt -full',
                    'design -stash '+label]
            commands += ['design -copy-from reference -as reference reference',
                'design -copy-from current -as current current', 'equiv_make reference current proof',
                'hierarchy -top proof', 'equiv_simple -short -seq 1', 'equiv_induct -seq 2',
                'equiv_status -assert']
            script.write_text('\n'.join(commands)+'\n')
            with log.open('w') as stream:
                subprocess.run([sys.executable, ROOT/'scripts/fpga/open_fpga_synth.py', '--worker', script],
                    stdout=stream, stderr=subprocess.STDOUT, check=True)
            binary = out/(name+'.vvp')
            compiler_flags = flags if mode=='fpga' else []
            with (out/(name+'_compile.log')).open('w') as stream:
                subprocess.run(['iverilog', '-g2012', '-s', 'tb', '-o', binary,
                    *compiler_flags, *sources, tb], stdout=stream, stderr=subprocess.STDOUT, check=True)
            result = subprocess.run(['vvp', binary], capture_output=True, text=True, check=True)
            simlog = out/(name+'_four_state.log')
            simlog.write_text(result.stdout)
            values = {k: int(v) for k, v in re.findall(r'(\w+)=(\d+)', result.stdout)}
            results.append(dict(mode=mode, sets=sets, line_shift=line_shift, depth=depth,
                formal_passed=True, four_state_checks=values['checks'], coverage=values,
                log_sha256=digest(log), four_state_log_sha256=digest(simlog)))
            print(json.dumps(results[-1]), flush=True)
    assert all(digest(path)==value for path, value in hashes.items())
    (out/'summary.json').write_text(json.dumps(dict(passed=True, input_constraints=[],
        actual_module_and_storage=True, all_input_bits_cover_0_1_x_z=True,
        source_sha256=hashes, cases=results), indent=2)+'\n')


if __name__=='__main__':
    main()
