#!/usr/bin/env python3
"""Create an isolated DMA candidate from the measured source snapshot."""
import hashlib
from pathlib import Path

root = Path(__file__).resolve().parents[3]
source = root / "build/verification/round46/pool_release/soc_pair_stage/candidate/rtl/npu/dma/block/axi_linear_block_dma.sv"
out = root / "build/verification/round47/dma-context-full"
text = source.read_text()
name = "module axi_linear_block_dma #("
replacement_name = "module axi_linear_block_dma_candidate #("
old = """    add_equal #(.p_width(ROW_CNT_W), .p_preserve_bits(1'b1)) u_rsp_row_equal (
        .i_a(rsp_row_equal_i_a), .i_b(rsp_row_equal_i_b),
        .i_target(rsp_row_equal_i_target), .i_carry_in(rsp_row_equal_i_carry_in),
        .o_equal(rsp_row_equal_o_equal)
    );"""
new = """    dma_context_rows_parallel #(.p_depth(RD_CTX_DEPTH), .p_row_width(ROW_CNT_W),
        .p_addr_width(RD_CTX_PTR_W)) u_rsp_row_equal_parallel (
        .clk(clk), .i_write(context_storage_i_wr_en), .i_write_addr(context_storage_i_wr_addr),
        .i_read_addr(rd_context_head), .i_write_rows(rd_incoming.response.rows),
        .i_current_row(rd_rsp_row_cnt), .o_equal(rsp_row_equal_o_equal)
    );"""
if text.count(name) != 1 or text.count(old) != 1:
    raise RuntimeError("Measured DMA source structure changed")
out.mkdir(parents=True, exist_ok=False)
candidate = out / "axi_linear_block_dma_candidate.sv"
candidate.write_text(text.replace(name, replacement_name, 1).replace(old, new, 1))
print("reference", hashlib.sha256(source.read_bytes()).hexdigest())
print("candidate", hashlib.sha256(candidate.read_bytes()).hexdigest())
