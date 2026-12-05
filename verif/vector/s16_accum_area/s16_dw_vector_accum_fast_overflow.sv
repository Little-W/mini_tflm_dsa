// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none
module s16_dw_vector_accum_fast_overflow (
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
  logic signed [63:0] accum[16], chosen[8], sum[8];
  logic signed [23:0] product[8];
  logic [24:0] low_sum[8];
  logic overflow_crossing[8], operand_known_zero[8];
  logic [7:0] pending_mask, lane_overflow;
  logic pending, pending_group, overflow_sticky;
  logic legal_base;

  assign legal_base = (i_issue_base == 0 || i_issue_base == 8);
  assign o_issue_ready = rst_n && !i_flush && !i_initialize && !i_snapshot_request && legal_base;
  assign o_snapshot_valid = rst_n && !i_flush && !i_initialize && i_snapshot_request;
  assign o_pending = pending;
  assign o_snapshot_overflow = overflow_sticky || (|lane_overflow);
  for (genvar lane=0; lane<8; lane++) begin : g_lane
    assign chosen[lane] = pending_group ? accum[lane+8] : accum[lane];
    assign sum[lane] = chosen[lane] + {{40{product[lane][23]}}, product[lane]};
    // 低位进位与高位边界并行计算，用于检测完整64位有符号溢出。
    assign low_sum[lane] = {1'b0, chosen[lane][23:0]} + {1'b0, product[lane]};
    assign overflow_crossing[lane] =
        ((!chosen[lane][63]) && (&chosen[lane][62:24]) && low_sum[lane][24]) ||
        (chosen[lane][63] && !(|chosen[lane][62:24]) && !low_sum[lane][24]);
    // 保留完整加法对操作数未知值的传播。
    assign operand_known_zero[lane] = ^(chosen[lane] ^ chosen[lane]) | ^(product[lane] ^ product[lane]);
    assign lane_overflow[lane] = pending && pending_mask[lane] &&
        (chosen[lane][63] == product[lane][23]) && (overflow_crossing[lane] ^ operand_known_zero[lane]);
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
