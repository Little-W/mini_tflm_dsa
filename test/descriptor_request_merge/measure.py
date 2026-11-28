#!/usr/bin/env python3
"""测量描述符范围、六输入请求归并和完整请求写入许可之间的组合路径。"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import runpy
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[2]
HERE=Path(__file__).resolve().parent
sys.path.insert(0,str(ROOT/'scripts/fpga'))
from netlist_metrics import connected_paths,register_origins


def body(case,reference):
    suffix='_reference' if reference else ''
    if case=='position':
        return 110,1,f'''conv_descriptor_position{suffix} #(.p_count_width(5)) u_position(
 .clk(i_clk),.rst_n(data_q[0]),.i_configure(data_q[1]),.i_commit(data_q[2]),.i_invalid(data_q[3]),
 .i_commit_position(data_q[4+:32]),.i_commit_rows(data_q[36+:5]),
 .i_position(data_q[41+:32]),.i_rows(data_q[73+:5]),.i_target(data_q[78+:32]),.o_equal(result[0]));
'''
    text=f'''conv_descriptor_extent{suffix} #(.p_rw(5)) u_extent(
 .i_tile_p0(data_q[0+:32]),.i_tile_q0(data_q[32+:32]),.i_tile_rows(data_q[64+:5]),
 .i_reduction_len(data_q[69+:32]),.i_position_count(data_q[101+:32]),
 .i_position_high_minus_one_q(data_q[133+:27]),
 .o_tile_rows_in_range(result[0]),.o_tile_q_before_end(result[1]));
'''
    if case=='extent':
        return 160,2,text
    text+=f'''conv_im2col_request_control{suffix} #(.p_size(16),.p_rw(5),
 .p_register_descriptor(1'b1),.p_preview_registered(1'b1)) u_request(
 .i_tile_rows(data_q[64+:5]),.i_tile_cols(data_q[160+:5]),
 .i_tile_valid(data_q[165]),.i_tile_ready(data_q[166]),.i_incoming_fast(data_q[167]),
 .i_incoming_padding(data_q[168]),.i_incoming_word_hit(data_q[169]),
 .i_fetch(data_q[170]),.i_current_word_hit(data_q[171]),.i_wr_valid(data_q[172]),
 .i_wr_ready(data_q[173]),.i_stream_request_eligible(data_q[174]),
 .i_row_request_eligible(data_q[175]),.i_tap_selected(data_q[176]),
 .i_tile_rows_in_range(result[0]),.i_tile_q_before_end(result[1]),.o_cache_req_valid(result[2]));
conv_im2col_request_write_enable u_write(
 .i_capture_ready(data_q[177]),.i_lookahead_active(data_q[178]),.i_error(data_q[179]),
 .i_lookahead_issue(data_q[180]),.i_request_valid(result[2]),
 .i_lookahead_preissued(data_q[181]),.o_write(result[3]));
'''
    return 182,4,text


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path,required=True)
    args=parser.parse_args();out=args.out.resolve();out.mkdir(parents=True,exist_ok=True)
    resolve=runpy.run_path(str(ROOT/'scripts/rtl/source_files.py'))['with_dependencies']
    cases={};hashes={}
    for case in ('request',):
        for reference in (True,False):
            name=case+('_reference' if reference else '_current')
            width,result_width,logic=body(case,reference)
            source=out/(name+'.sv')
            source.write_text(f'''// 保存全部计算输入和完整结果，测量实际组合连接。
module measurement(
 input logic i_clk, // 输入与结果寄存器的采样时钟
 input logic [{width-1}:0] i_data, // 相互独立的模块输入
 output logic [{result_width-1}:0] o_data // 完整范围、请求或位置结果
);
logic [{width-1}:0] data_q;
logic [{result_width-1}:0] result;
always_ff @(posedge i_clk)begin data_q<=i_data;o_data<=result;end
{logic}
endmodule
''')
            sources=resolve([source,*sorted((HERE/'reference').glob('*.sv'))],ROOT)
            cases[name]=dict(top='measurement',parameters={},options=['-D','SYNTHESIS=1','-D','XILINX_FPGA=1'],
                sources=list(map(str,sources)),configuration='完整计算输入与结果寄存器')
            hashes.update({str(path):hashlib.sha256(path.read_bytes()).hexdigest() for path in sources})
    config=out/'cases.json';config.write_text(json.dumps(cases,ensure_ascii=False,indent=2)+'\n')
    rows={}
    for name in cases:
        commands=[
            [sys.executable,ROOT/'scripts/fpga/open_fpga_synth.py','--case-config',config,'--cases',name,
             '--out',out/'pre','--through','pre_lut'],
            [sys.executable,ROOT/'scripts/fpga/remap_fpga_luts.py','--source',out/'pre'/name,
             '--out',out/(name+'_mapped'),'--mode','physical-cost','--delay-target-ps','6667',
             '--wire-delay-ps','300','--max-lut-inputs','8','--discard-abc9-temporaries']]
        for index,command in enumerate(commands):
            with (out/(name+f'_{index}.log')).open('w') as log:
                subprocess.run(list(map(str,command)),cwd=ROOT,stdout=log,stderr=subprocess.STDOUT,check=True)
        metrics=json.loads((out/(name+'_mapped')/'metrics.json').read_text())
        if not metrics['paths']['graph_complete'] or metrics['paths']['combinational_cycle_nodes']:
            raise RuntimeError('寄存器间映射图未完成')
        module=json.loads((out/(name+'_mapped')/'mapped.json').read_text())['modules']['measurement']
        for key,value in register_origins(out/'pre'/name/'pre_lut.il').items():
            if key in module['cells']:
                module['cells'][key].setdefault('attributes',{})['fpga_register_origin']=value
        def target_root(cell_name,cell,port):
            origin=cell.get('attributes',{}).get('fpga_register_origin','')
            if name.startswith('position'):
                return 'u_position.position_end' in origin
            match=re.fullmatch(r'data_q \[(\d+)\]',origin)
            return match is not None and 133<=int(match[1])<160
        def target_sink(cell_name,cell,port):
            return cell.get('attributes',{}).get('fpga_register_origin','').startswith('o_data')
        targeted=connected_paths(module,root_filter=target_root,sink_filter=target_sink)
        late_inputs={}
        data_bits=module['netnames']['data_q']['bits']
        for field,number in [('valid',165),('ready',166),('fast',167),('padding',168),('word_hit',169)]:
            selected=connected_paths(module,root_filter=lambda _,cell,port,bit=data_bits[number]:
                                     bit in cell['connections'].get(port,[]),sink_filter=target_sink)
            late_inputs[field]=selected['longest_register_path_cells']
        verification=json.loads((out/(name+'_mapped')/'verification.json').read_text())
        if not verification['passed']:raise RuntimeError('映射功能比较未通过')
        rows[name]=dict(resources=metrics['resources'],paths=metrics['paths'],targeted_paths=targeted,
                       late_input_to_saved_depth=late_inputs,mapping_functionally_verified=True)
        (out/'progress.json').write_text(json.dumps(rows,ensure_ascii=False,indent=2)+'\n')
        print(json.dumps(dict(case=name,logic_lut=metrics['resources']['logic_lut_cells'],
            max_depth=metrics['paths']['longest_register_path_cells'])),flush=True)
    if any(hashlib.sha256(Path(path).read_bytes()).hexdigest()!=expected for path,expected in hashes.items()):
        raise RuntimeError('测量期间输入文件发生变化')
    report=dict(passed=True,source_sha256=hashes,cases=rows,reference_revision='c37612c4',
        clock_target_ps=6667,wire_delay_ps=300,method='Xilinx 7-series physical LUT cost mapping')
    (out/'summary.json').write_text(json.dumps(report,ensure_ascii=False,indent=2)+'\n')


if __name__=='__main__':
    main()
