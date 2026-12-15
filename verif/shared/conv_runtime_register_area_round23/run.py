#!/usr/bin/env python3
"""逐周期比较卷积运行寄存器参考实现与候选实现。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys
import tempfile

ROOT=Path(__file__).resolve().parents[3]
HERE=Path(__file__).resolve().parent
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'veri/sim'))
from build_paths import resolve_build_directory,tool_environment


def sha(path): return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def make_testbench(reference):
    ports=[]
    for line in reference.splitlines():
        match=re.match(r'^\s*(input wire|output)\s+(.+?)\s+(\w+)\s*,?\s*(?://.*)?$',line)
        if match: ports.append(match.groups())
    if len(ports)<100 or len({name for _,_,name in ports})!=len(ports):
        raise ValueError('模块端口解析不完整')
    inputs=[(kind,name) for direction,kind,name in ports if direction=='input wire']
    outputs=[(kind,name) for direction,kind,name in ports if direction=='output']
    lines=['`timescale 1ns/1ps','module tb_runtime_compare;',
           'import conv_im2col_pkg::*;','import conv_im2col_frontend_pkg::*;',
           'localparam int p_size=16,p_slot_width=2,p_count_width=5,p_chunk_width=4,',
           'p_coord_width=35,p_read_width=64,p_word_shift=3,p_row_high_width=27,p_saved_group_lanes=8,',
           'p_cache_sets=16,p_cache_ways=2,p_register_descriptor=1,',
           'p_prepared_tile_width=458+2*p_coord_width+3*p_count_width+p_slot_width+p_saved_group_lanes-p_word_shift;',
           'localparam int p_prepared_count_w=p_count_width,p_prepared_slot_w=p_slot_width,p_prepared_coord_w=p_coord_width;',
           '`include "conv_im2col_prepared_tile.svh"','prepared_tile_t tile;']
    lines += [f'{kind} {name};' for kind,name in inputs]
    lines += [f'{kind} {name}_reference, {name}_candidate;' for kind,name in outputs]
    connections=lambda suffix: ',\n'.join(f'.{name}({name if direction=="input wire" else name+suffix})'
                                          for direction,_,name in ports)
    parameters=(' #(.p_size(p_size),.p_slot_width(p_slot_width),.p_count_width(p_count_width),'
                '.p_chunk_width(p_chunk_width),.p_coord_width(p_coord_width),.p_read_width(p_read_width),'
                '.p_word_shift(p_word_shift),.p_row_high_width(p_row_high_width),.p_cache_sets(p_cache_sets),'
                '.p_cache_ways(p_cache_ways),.p_saved_group_lanes(p_saved_group_lanes),'
                '.p_register_descriptor(p_register_descriptor),.p_prepared_tile_width(p_prepared_tile_width)) ')
    lines += ['conv_im2col_runtime_registers_reference'+parameters+'ref_dut (',connections('_reference'),');',
              'conv_im2col_runtime_registers'+parameters+'cand_dut (',connections('_candidate'),');',
              'always #5 clk=~clk;','integer checks=0;',
              'task automatic compare_outputs;','checks++;']
    lines += [f'if ({name}_reference !== {name}_candidate) $fatal(1,"output {name} differs");'
              for _,name in outputs]
    lines += ['endtask','task automatic step; #1;compare_outputs();@(posedge clk);#1;compare_outputs();@(negedge clk);endtask',
              'initial begin']
    lines += [f'{name}=\'0;' for _,name in inputs if name not in ('clk','rst_n','i_state')]
    lines += ['clk=0;rst_n=0;i_state=IDLE;tile=\'0;@(negedge clk);step();rst_n=1;',
              'i_state=IDLE;i_cfg.group_c=3;i_cfg_valid=1;i_cfg_ready=1;',
              'i_tile_commit=0;i_stream_operation_accept=0;step();',
              'i_cfg_valid=0;i_tile_commit=0;i_stream_operation_accept=0;step();',
              'tile=\'0;tile.fast=1;tile.invalid=0;tile.reduction=5;tile.tap=19;tile.channel=7;',
              'i_committing_tile=tile;i_tile_commit=1;step();i_tile_commit=0;',
              'i_state=Q_DECODE;i_prepared_reduction_valid=1;i_prepared_tap=23;i_prepared_channel=9;step();',
              'i_prepared_reduction_valid=0;i_group_shape_o_valid=1;i_group_width_shift=1;',
              'i_group_range_channel[2]=3;step();i_group_shape_o_valid=0;i_current_q_div3=1;i_current_q_remainder=2;step();',
              'i_state=st_t\'(27\'d0);i_stream_response_error=1;i_stream_operation_accept=0;step();',
              'i_stream_response_error=0;i_stream_operation_accept=1;step();',
              'i_stream_operation_accept=0;i_tile_commit=1;tile.reduction=0;i_committing_tile=tile;step();',
              'i_tile_commit=0;i_state=Q_START;step();i_state=Q_WAIT;step();',
              'i_state=IDLE;repeat(4) step();',
              '`ifdef FOUR_STATE',
              'i_state=Q_DECODE;i_cfg_valid=1\'bx;i_tile_commit=1\'bz;i_prepared_reduction_valid=1\'bx;step();',
              'i_cfg_valid=0;i_tile_commit=0;i_prepared_reduction_valid=0;',
              'i_state=st_t\'(27\'bx);step();i_state=IDLE;',
              '`endif',
              'for (int n=0;n<3000;n++) begin',
              'int action;action=int\'($urandom_range(0,4));',
              'i_cfg_valid=(action==0) ? 1\'b1 : ((action==4) ? 1\'($urandom) : 1\'b0);',
              'i_cfg_ready=(action==0);i_tile_commit=(action==1);',
              'i_stream_response_error=(action==2);i_stream_operation_accept=(action==3);',
              'i_prepared_reduction_valid=1\'($urandom);i_group_shape_o_valid=1\'($urandom);',
              'i_prepared_tap=$urandom;i_prepared_channel=16\'($urandom);i_group_width_shift=5\'($urandom);',
              'i_current_q_div3=5\'($urandom);i_current_q_remainder=16\'($urandom);',
              'i_group_range_channel={$urandom,$urandom,$urandom};',
              'tile.fast=1\'($urandom);tile.invalid=1\'($urandom);tile.tap=$urandom;tile.channel=$urandom;',
              'tile.reduction=$urandom;tile.position=$urandom;tile.rows=p_count_width\'($urandom);',
              'i_committing_tile=tile;',
              'case (n%7) 0:i_state=IDLE;1:i_state=Q_DECODE;2:i_state=Q_START;3:i_state=Q_WAIT;',
              '4:i_state=STREAM;5:i_state=P_WAIT;default:i_state=DESCRIPTOR_CHECK;endcase',
              'if (action!=4) i_state=st_t\'(27\'d0);',
              'if (n%173==0) rst_n=0;else rst_n=1;',
              '`ifdef FOUR_STATE',
              'if (n%101==0) i_tile_commit=1\'bx;',
              'if (n%103==0) i_stream_response_error=1\'bz;',
              'if (n%107==0) i_prepared_reduction_valid=1\'bx;',
              '`endif',
              'step();end',
              '$display("RUNTIME_COMPARE_PASS checks=%0d directed=10 random=3000",checks);$finish;',
              'end','initial begin #1000000;$fatal(1,"test timeout");end','endmodule']
    return '\n'.join(lines)+'\n'


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--backend',choices=('vcs','verilator'),required=True)
    parser.add_argument('--vcs',default='vcs');parser.add_argument('--verilator',default='verilator')
    parser.add_argument('--container-vcs',default='/home/yusen/synopsys_2024/vcs/W-2024.09-SP1/bin/vcs')
    parser.add_argument('--out',type=Path,default=ROOT/'build/verification/conv_runtime_register_area_round23')
    args=parser.parse_args();tool=shutil.which(getattr(args,args.backend))
    if not tool:parser.error(args.backend+' not found')
    tool=Path(tool).resolve();base=resolve_build_directory(args.out);base.mkdir(parents=True,exist_ok=True)
    out=resolve_build_directory(tempfile.mkdtemp(prefix='run-',dir=base));env=tool_environment(out)
    reference=HERE/'reference.sv';candidate=HERE/'candidate.sv';text=reference.read_text()
    if text.count('module conv_im2col_runtime_registers #(')!=1:raise ValueError('参考模块声明不唯一')
    renamed=out/'reference.sv';renamed.write_text(text.replace('module conv_im2col_runtime_registers #(',
                                      'module conv_im2col_runtime_registers_reference #(',1))
    tb=out/'tb_runtime_compare.sv';tb.write_text(make_testbench(text))
    resolver=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))
    original=ROOT/'rtl/npu/conv/im2col/control/conv_im2col_runtime_registers.sv'
    packages=[ROOT/'rtl/npu/conv/im2col/conv_im2col_pkg.sv',ROOT/'rtl/npu/conv/im2col/conv_im2col_frontend_pkg.sv']
    deps=resolver['with_dependencies']([*packages,original],ROOT)
    deps=[path for path in deps if path.resolve()!=original.resolve()]
    sources=[*deps,renamed,candidate,tb]
    inputs=[reference,candidate,Path(__file__).resolve(),ROOT/'include/conv_im2col_prepared_tile.svh',
            ROOT/'scripts/rtl/source_files.py',ROOT/'veri/sim/build_paths.py',ROOT/'veri/sim/run_simv_lxc.sh',tool,*deps]
    hashes={str(path):sha(path) for path in inputs}
    launcher=ROOT/'veri/sim/run_simv_lxc.sh'
    if args.backend=='vcs':
        env['VCS']=str(tool)
        with tool.open('rb') as stream:native=stream.read(4)==b'\x7fELF'
        compiler=str(tool) if native else args.container_vcs
        commands=[['/bin/bash',str(launcher),'/bin/bash','-c','exec "$@"','vcs-compile',compiler,
                   '-full64','-sverilog','-timescale=1ns/1ps','+define+FOUR_STATE',
                   '+incdir+'+str(ROOT/'include'),'-top','tb_runtime_compare','-Mdir='+str(out/'csrc'),
                   '-o',str(out/'simv'),*map(str,sources)],['/bin/bash',str(launcher),str(out/'simv')]]
    else:
        commands=[[str(tool),'--binary','--timing','--assert','--timescale','1ns/1ps',
                   '-I'+str(ROOT/'include'),'--top-module','tb_runtime_compare',
                   '--Mdir',str(out/'obj'),'-j','1',*map(str,sources)],[str(out/'obj/Vtb_runtime_compare')]]
    for index,command in enumerate(commands):
        try:result=subprocess.run(command,cwd=out,env=env,text=True,capture_output=True,timeout=900)
        except subprocess.TimeoutExpired:
            (out/'failure.json').write_text(json.dumps({'passed':False,'process_state':'unconfirmed_after_timeout'})+'\n')
            raise
        output=result.stdout+result.stderr;(out/f'step{index}.log').write_text(output)
        if result.returncode or re.search(r'(?im)^\s*(?:%Warning|Warning(?:-|:)|Fatal:|Error(?:-|:)|.*?:\s*warning:)',output):
            raise RuntimeError(f'执行失败或存在未审核诊断：{out / f"step{index}.log"}')
    expected_checks=6036 if args.backend=='vcs' else 6032
    marker=f'RUNTIME_COMPARE_PASS checks={expected_checks} directed=10 random=3000'
    if sum(line==marker for line in result.stdout.splitlines())!=1:raise RuntimeError('测试标记不完整')
    if hashes!={str(path):sha(path) for path in inputs}:raise RuntimeError('测试期间输入发生变化')
    (out/'summary.json').write_text(json.dumps({'passed':True,'backend':args.backend,
        'inputs':hashes,'commands':commands,'marker':marker},indent=2)+'\n')
    print('RUNTIME_COMPARE_PASS backend='+args.backend+' output='+str(out))


if __name__=='__main__':main()
