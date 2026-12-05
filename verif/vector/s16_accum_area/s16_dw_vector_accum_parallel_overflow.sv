// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none
module s16_dw_vector_accum_parallel_overflow (
  input wire logic clk, rst_n, i_flush, i_initialize,
  input wire logic [1023:0] i_bias,
  input wire logic i_issue_valid,
  output logic o_issue_ready,
  input wire logic [4:0] i_issue_base,
  input wire logic [7:0] i_issue_mask,
  input wire logic [127:0] i_activation,
  input wire logic [63:0] i_weight,
  input wire logic i_snapshot_request,
  output logic o_snapshot_valid,
  input wire logic i_snapshot_ready,
  output logic [1023:0] o_snapshot_data,
  output logic o_pending, o_snapshot_overflow
);
  logic signed [63:0] accum[16], chosen[8], sum[8], sum_low[8], sum_high[8];
  logic signed [23:0] product[8];
  logic [7:0] pending_mask, lane_overflow;
  logic pending, pending_group, overflow_sticky;
  logic legal_base;

  assign legal_base = (i_issue_base == 0 || i_issue_base == 8);
  assign o_issue_ready = rst_n && !i_flush && !i_initialize && !i_snapshot_request && legal_base;
  assign o_snapshot_valid = rst_n && !i_flush && !i_initialize && i_snapshot_request;
  assign o_pending = pending;
  assign o_snapshot_overflow = overflow_sticky || (|lane_overflow);
  for (genvar lane=0; lane<8; lane++) begin : g_lane
    logic low_overflow, high_overflow;
    assign chosen[lane] = pending_group ? accum[lane+8] : accum[lane];
    assign sum[lane] = chosen[lane] + {{40{product[lane][23]}}, product[lane]};
    // 两组并行计算溢出，组别选择发生在完整加法结果之后。
    assign sum_low[lane] = accum[lane] + {{40{product[lane][23]}}, product[lane]};
    assign sum_high[lane] = accum[lane+8] + {{40{product[lane][23]}}, product[lane]};
    assign low_overflow = (accum[lane][63] == product[lane][23]) &&
                          (sum_low[lane][63] != accum[lane][63]);
    assign high_overflow = (accum[lane+8][63] == product[lane][23]) &&
                           (sum_high[lane][63] != accum[lane+8][63]);
    assign lane_overflow[lane] = pending && pending_mask[lane] &&
                                 (pending_group ? high_overflow : low_overflow);
    assign o_snapshot_data[64*lane+:64] = pending && pending_mask[lane] && !pending_group ? sum[lane] : accum[lane];
    assign o_snapshot_data[64*(lane+8)+:64] = pending && pending_mask[lane] && pending_group ? sum[lane] : accum[lane+8];
    always_ff @(posedge clk) begin
      if (rst_n && !i_flush) begin
        if (i_initialize || (o_snapshot_valid && i_snapshot_ready)) begin
          accum[lane] <= $signed(i_bias[64*lane+:64]);
          accum[lane+8] <= $signed(i_bias[64*(lane+8)+:64]);
        end else if (pending && pending_mask[lane]) begin
          if (pending_group) accum[lane+8] <= sum[lane];
          else accum[lane] <= sum[lane];
        end
      end
    end
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin pending <= 0; pending_mask <= 0; pending_group <= 0; overflow_sticky <= 0; end
    else if (i_flush) begin pending <= 0; pending_mask <= 0; overflow_sticky <= 0; end
    else if (i_initialize || (o_snapshot_valid && i_snapshot_ready)) begin
      pending <= 0; pending_mask <= 0; overflow_sticky <= 0;
    end else begin
      if (pending && (|lane_overflow)) overflow_sticky <= 1'b1;
      pending <= i_issue_valid && o_issue_ready;
      if (i_issue_valid && o_issue_ready) begin
        pending_group <= i_issue_base[3]; pending_mask <= i_issue_mask;
        for (int lane=0; lane<8; lane++)
          product[lane] <= $signed(i_activation[16*lane+:16]) * $signed(i_weight[8*lane+:8]);
      end
    end
  end
endmodule
`default_nettype wire
