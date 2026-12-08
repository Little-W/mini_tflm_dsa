// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module dma_context_test_wrapper #(
    parameter bit p_candidate = 0
) (
    input wire logic clk, rst_n, abort, rd_start, arready, rvalid, rlast,
    input wire logic [2:0] tag,
    input wire logic [31:0] base, rows,
    input wire logic [63:0] rdata,
    input wire logic [1:0] rresp,
    output logic [277:0] signature,
    output logic [2:0] context_count,
    output logic same_slot_write_finish
);
    logic ready, busy, done, finish, error, arvalid, rready, use16, raw_valid;
    logic [2:0] rsp_tag, finish_tag, arsize;
    logic [31:0] araddr;
    logic [7:0] arlen;
    logic [1:0] arburst, slot;
    logic [3:0] row, col, raw_row, raw_col;
    logic [63:0] raw_data;
    logic signed [15:0] lane_data [8];
    logic lane_valid [8];
    logic [127:0] lane_data_packed;
    logic [7:0] lane_valid_packed;
    for (genvar lane = 0; lane < 8; lane++) begin : g_lanes
        assign lane_data_packed[16*lane+:16] = lane_data[lane];
        assign lane_valid_packed[lane] = lane_valid[lane];
    end
`define DMA_CONNECTIONS \
    .clk(clk), .rst_n(rst_n), .abort(abort), .rd_start(rd_start), .rd_start_ready(ready), \
    .rd_tag(tag), .rd_response_tag(rsp_tag), .rd_finish_tag(finish_tag), .rd_linear_read_mode(1'b1), \
    .rd_base_addr(base), .rd_row_stride(32'd8), .rd_rows_to_read(rows), .rd_valid_cols(32'd8), \
    .rd_burst_len_m1(8'd0), .rd_slot_id(2'd0), .rd_use_16bits(1'b0), .rd_lhs_zp(32'sd0), \
    .rd_busy(busy), .rd_done(done), .rd_finish_beat(finish), \
    .wr_start(1'b0), .wr_base_addr(32'd0), .wr_row_stride(32'd0), .wr_rows_to_write(32'd0), \
    .wr_burst_len_m1(8'd0), .wr_busy(), .wr_done(), .src_wdata(64'd0), .src_wmask(8'd0), \
    .src_wvalid(1'b0), .src_wready(), .m_axi_arvalid(arvalid), .m_axi_arready(arready), \
    .m_axi_araddr(araddr), .m_axi_arlen(arlen), .m_axi_arsize(arsize), .m_axi_arburst(arburst), \
    .m_axi_rvalid(rvalid), .m_axi_rready(rready), .m_axi_rdata(rdata), .m_axi_rresp(rresp), .m_axi_rlast(rlast), \
    .m_axi_awvalid(), .m_axi_awready(1'b0), .m_axi_awaddr(), .m_axi_awlen(), .m_axi_awsize(), .m_axi_awburst(), \
    .m_axi_wvalid(), .m_axi_wready(1'b0), .m_axi_wdata(), .m_axi_wstrb(), .m_axi_wlast(), \
    .m_axi_bvalid(1'b0), .m_axi_bready(), .m_axi_bresp(2'b00), .wr_slot(slot), .wr_row(row), \
    .wr_col_base(col), .wr_data(lane_data), .wr_valid(lane_valid), .wr_use_16bits(use16), \
    .rd_raw_data(raw_data), .rd_raw_valid(raw_valid), .rd_raw_row(raw_row), .rd_raw_col_base(raw_col), \
    .rd_error(error), .wr_error()
    if (p_candidate) begin : g_candidate
        axi_linear_block_dma_candidate #(.BUS_WIDTH(64), .READ_OUTSTANDING(4), .RD_CONTEXT_DEPTH(4)) dut (`DMA_CONNECTIONS);
        assign context_count = dut.rd_context_count;
        assign same_slot_write_finish = dut.context_storage_i_wr_en && dut.rd_finish_beat &&
            dut.context_storage_i_wr_addr == dut.rd_context_head;
    end else begin : g_reference
        axi_linear_block_dma #(.BUS_WIDTH(64), .READ_OUTSTANDING(4), .RD_CONTEXT_DEPTH(4)) dut (`DMA_CONNECTIONS);
        assign context_count = dut.rd_context_count;
        assign same_slot_write_finish = dut.context_storage_i_wr_en && dut.rd_finish_beat &&
            dut.context_storage_i_wr_addr == dut.rd_context_head;
    end
`undef DMA_CONNECTIONS
    assign signature = {ready, busy, done, finish, error, arvalid, rready, use16, raw_valid,
        rsp_tag, finish_tag, arsize, araddr, arlen, arburst, slot, row, col, raw_row, raw_col,
        raw_data, lane_data_packed, lane_valid_packed};
endmodule

module dma_context_full_tb;
    logic clk = 0, rst_n = 0, abort = 0, rd_start = 0, arready = 0, rvalid = 0, rlast = 0;
    logic [2:0] tag = 0;
    logic [31:0] base = 0, rows = 1;
    logic [63:0] rdata = 0;
    logic [1:0] rresp = 0;
    logic [277:0] reference, candidate;
    logic [2:0] reference_count, candidate_count;
    logic reference_same, candidate_same;
    int empty_cycles, busy_cycles, simultaneous, aborted, stalled, responses;
    dma_context_test_wrapper #(.p_candidate(0)) u_reference (
        .clk, .rst_n, .abort, .rd_start, .arready, .rvalid, .rlast, .tag, .base, .rows, .rdata, .rresp,
        .signature(reference), .context_count(reference_count), .same_slot_write_finish(reference_same)
    );
    dma_context_test_wrapper #(.p_candidate(1)) u_candidate (
        .clk, .rst_n, .abort, .rd_start, .arready, .rvalid, .rlast, .tag, .base, .rows, .rdata, .rresp,
        .signature(candidate), .context_count(candidate_count), .same_slot_write_finish(candidate_same)
    );
    task automatic check(input int cycle);
        if ({reference, reference_count, reference_same} !== {candidate, candidate_count, candidate_same})
            $fatal(1, "Mismatch at cycle %0d", cycle);
    endtask
    initial begin
        #1; clk = 1; #1; clk = 0; rst_n = 1;
        for (int cycle = 0; cycle < 30000; cycle++) begin
            rst_n = (cycle % 1009 != 0);
            abort = ($urandom_range(0, 200) == 0);
            if (cycle >= 20000 && reference_count != 0 && cycle % 17 == 0) abort = 1;
            rd_start = $urandom_range(0, 3) != 0;
            arready = 1'($urandom); rvalid = 1'($urandom); rlast = 1;
            tag = 3'($urandom); base = {$urandom} & 32'h0000fff8;
            rows = 32'($urandom_range(1, 4)); rdata = {$urandom, $urandom}; rresp = 0;
            #1; check(cycle);
            if (reference_count == 0) empty_cycles++;
            else busy_cycles++;
            if (reference_same) simultaneous++;
            if (abort && reference_count != 0) aborted++;
            if (u_reference.arvalid && !arready) stalled++;
            if (rvalid && u_reference.rready) responses++;
            clk = 1; #1; check(cycle); clk = 0;
        end
        $display("PASS: 30000 cycles empty=%0d busy=%0d same_slot=%0d abort=%0d stalled=%0d response=%0d",
            empty_cycles, busy_cycles, simultaneous, aborted, stalled, responses);
        if (!(empty_cycles != 0 && busy_cycles != 0 && simultaneous != 0 &&
              aborted != 0 && stalled != 0 && responses != 0))
            $fatal(1, "Coverage missing");
        $finish;
    end
endmodule

`default_nettype wire
