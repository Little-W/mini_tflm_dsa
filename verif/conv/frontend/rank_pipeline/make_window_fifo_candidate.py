#!/usr/bin/env python3
"""从综合快照生成窗口响应缓冲的独立DMA候选。"""
import argparse
import hashlib
import json
from pathlib import Path
import sys

ROOT=Path(__file__).resolve().parents[4]
HERE=Path(__file__).resolve().parent
SNAPSHOT=ROOT/'build/verification/soc_synthesis_snapshots/snapshot-u8ncx_h8'
REFERENCE=SNAPSHOT/'rtl/npu/dma/block/axi_dual_block_dma.sv'
REFERENCE_SHA='7adf3f6c40d7b3b720f97520d3f9399c5c3842b0f7880467aac317244ed01164'
sys.dont_write_bytecode=True
sys.path.insert(0,str(ROOT/'verif/capacity'))
from capacity_test_paths import prepare_output


def sha(data):
    return hashlib.sha256(data).hexdigest()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path)
    args=parser.parse_args()
    source=REFERENCE.read_bytes()
    fifo=(HERE/'window_response_fifo2.sv').read_bytes()
    if sha(source)!=REFERENCE_SHA:
        raise RuntimeError('Reference DMA source differs from the recorded synthesis snapshot')
    out,_,_=prepare_output(parser,args.out,'window_fifo_candidate',group='conv')
    text=source.decode('utf-8')
    insert='''    // 保存窗口响应的全部字段，并由寄存占用状态产生上游接收资格。
    localparam int p_window_rsp_width = 2 + CONV_CW + 16*WINDOW_LANES + WINDOW_LANES + 2;
    logic queue_rsp_valid, queue_rsp_ready, queue_rsp_last, queue_rsp_error, queue_busy;
    logic [1:0] queue_rsp_tag;
    logic [CONV_CW-1:0] queue_rsp_col;
    logic signed [15:0] queue_rsp_data[WINDOW_LANES];
    logic [WINDOW_LANES-1:0] queue_rsp_mask;
    logic [WINDOW_LANES-1:0][15:0] queue_rsp_packed, buffer_rsp_packed;
    logic [p_window_rsp_width-1:0] buffer_rsp_input, buffer_rsp_output;
    logic buffer_rsp_busy;
    for (genvar response_lane=0;response_lane<WINDOW_LANES;response_lane++) begin : g_rsp_buffer_lane
        assign queue_rsp_packed[response_lane] = queue_rsp_data[response_lane];
        assign win_rsp_data[response_lane] = win_rsp_valid ? $signed(buffer_rsp_packed[response_lane]) : 16'sd0;
    end
    assign buffer_rsp_input = {queue_rsp_tag,queue_rsp_col,queue_rsp_packed,queue_rsp_mask,
                               queue_rsp_last,queue_rsp_error};
    assign {win_rsp_tag,win_response_col,buffer_rsp_packed,win_rsp_mask,win_rsp_last,win_rsp_error} =
        win_rsp_valid ? buffer_rsp_output : '0;
    assign win_busy = queue_busy || buffer_rsp_busy;
    window_response_fifo2 #(.p_width(p_window_rsp_width)) u_window_response_fifo (
        .i_clk(clk),.i_rst_n(rst_n),.i_clear(cfg_fire),.i_valid(queue_rsp_valid),
        .o_ready(queue_rsp_ready),.i_data(buffer_rsp_input),.o_valid(win_rsp_valid),
        .i_ready(win_rsp_ready),.o_data(buffer_rsp_output),.o_busy(buffer_rsp_busy));

'''
    changes=[
        ('    assign win_rsp_col=32\'(win_response_col);',insert+'    assign win_rsp_col=32\'(win_response_col);'),
        ('''        .rsp_valid(win_rsp_valid),.rsp_ready(win_rsp_ready),.rsp_tag(win_rsp_tag),
        .rsp_col(win_response_col),.rsp_data(win_rsp_data),.rsp_mask(win_rsp_mask),
        .rsp_last(win_rsp_last),.rsp_error(win_rsp_error),.busy(win_busy),''',
         '''        .rsp_valid(queue_rsp_valid),.rsp_ready(queue_rsp_ready),.rsp_tag(queue_rsp_tag),
        .rsp_col(queue_rsp_col),.rsp_data(queue_rsp_data),.rsp_mask(queue_rsp_mask),
        .rsp_last(queue_rsp_last),.rsp_error(queue_rsp_error),.busy(queue_busy),''')]
    for old,new in changes:
        if text.count(old)!=1: raise RuntimeError('Reference DMA source no longer matches transformation')
        text=text.replace(old,new,1)
    candidate=out/'axi_dual_block_dma.sv'
    candidate.write_text(text,encoding='utf-8')
    fifo_path=out/'window_response_fifo2.sv'
    fifo_path.write_bytes(fifo)
    if sha(REFERENCE.read_bytes())!=sha(source) or sha((HERE/'window_response_fifo2.sv').read_bytes())!=sha(fifo):
        raise RuntimeError('Candidate inputs changed during generation')
    manifest={'reference':str(REFERENCE),'reference_sha256':sha(source),'candidate':str(candidate),
              'candidate_sha256':sha(candidate.read_bytes()),'fifo':str(fifo_path),'fifo_sha256':sha(fifo),
              'generator_sha256':sha(Path(__file__).read_bytes()),'scope':'isolated window response candidate'}
    (out/'manifest.json').write_text(json.dumps(manifest,indent=2)+'\n')
    print(json.dumps(manifest,indent=2),flush=True)


if __name__=='__main__':
    main()
