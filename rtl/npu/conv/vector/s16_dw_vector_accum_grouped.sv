// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

module s16_dw_vector_accum_grouped (
  input  wire logic          clk,
  input  wire logic          rst_n,
  input  wire logic          i_flush,
  input  wire logic          i_initialize,
  input  wire logic [1023:0] i_bias,
  input  wire logic          i_issue_valid,
  output logic               o_issue_ready,
  input  wire logic [4:0]    i_issue_base,
  input  wire logic [7:0]    i_issue_mask,
  input  wire logic [127:0]  i_activation,
  input  wire logic [63:0]   i_weight,
  input  wire logic          i_snapshot_request,
  output logic               o_snapshot_valid,
  input  wire logic          i_snapshot_ready,
  output logic [1023:0]      o_snapshot_data,
  output logic               o_pending,
  output logic               o_snapshot_overflow
);

  //! 0. Helper
  //! ---------

  localparam int unsigned p_lane_count  = 8;
  localparam int unsigned p_group_count = 2 * p_lane_count;
  logic signed [31:0] accum [p_group_count];
  logic signed [15:0] pending_act [p_lane_count];
  logic signed [7:0]  pending_wgt [p_lane_count];
  logic signed [23:0] pending_product [p_lane_count];
  logic signed [31:0] pending_accum_base [p_lane_count];
  logic signed [32:0] pending_mac_sum [p_lane_count];
  logic signed [63:0] bias [p_group_count];
  logic signed [63:0] snapshot_sum [p_group_count];
  logic signed [31:0] snapshot_accum [p_group_count];

  logic [p_lane_count-1:0] lane_overflow;
  logic [p_lane_count-1:0] pending_mask;

  logic legal_base;
  logic issue_ready;
  logic issue_fire;
  logic snapshot_valid;
  logic snapshot_fire;
  logic pending;
  logic pending_group;
  logic overflow_sticky;

  //! 1. Input Decode
  //! ---------------

  assign legal_base = (i_issue_base == 5'd0) || (i_issue_base == 5'd8);
  assign issue_ready = rst_n && !i_flush && !i_initialize &&
                       !i_snapshot_request && legal_base;
  assign issue_fire = i_issue_valid && issue_ready;

  assign snapshot_valid = rst_n && !i_flush && !i_initialize &&
                          i_snapshot_request;
  assign snapshot_fire = snapshot_valid && i_snapshot_ready;

  // 在发射边沿仅寄存激活与权重操作数（可被打包进 DSP48E1 AREG/BREG），
  // 乘加与溢出检查在 pending 周期基于已提交的 accum 完成，消除 BRAM -> DSP 组合路径。
  for (genvar lane = 0; lane < p_lane_count; lane++) begin : g_lane
    assign pending_product[lane] = pending_act[lane] * pending_wgt[lane];
    assign pending_accum_base[lane] = pending_group ?
        accum[lane + p_lane_count] : accum[lane];
    assign pending_mac_sum[lane] =
        {{1{pending_accum_base[lane][31]}}, pending_accum_base[lane]} +
        {{9{pending_product[lane][23]}}, pending_product[lane]};
    assign lane_overflow[lane] = pending && pending_mask[lane] &&
        (pending_mac_sum[lane][32] != pending_mac_sum[lane][31]);
  end

  //! 2. Register Update
  //! ------------------

  for (genvar lane = 0; lane < p_lane_count; lane++) begin : g_accumulator_update
    always_ff @(posedge clk) begin
      if (rst_n && !i_flush) begin
        if (i_initialize || snapshot_fire) begin
          bias[lane] <= $signed(i_bias[64 * lane +: 64]);
          bias[lane + p_lane_count] <=
              $signed(i_bias[64 * (lane + p_lane_count) +: 64]);
          accum[lane] <= 32'sd0;
          accum[lane + p_lane_count] <= 32'sd0;
        end else if (pending && pending_mask[lane]) begin
          if (pending_group) begin
            accum[lane + p_lane_count] <= pending_mac_sum[lane][31:0];
          end else begin
            accum[lane] <= pending_mac_sum[lane][31:0];
          end
        end
      end
    end
  end

  // 无异步复位操作数寄存器，便于综合直接吸收到 DSP48E1 AREG/BREG。
  always_ff @(posedge clk) begin
    if (issue_fire) begin
      for (int lane = 0; lane < p_lane_count; lane++) begin
        pending_act[lane] <= $signed(i_activation[16 * lane +: 16]);
        pending_wgt[lane] <= $signed(i_weight[8 * lane +: 8]);
      end
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pending          <= 1'b0;
      pending_mask     <= '0;
      pending_group    <= 1'b0;
      overflow_sticky  <= 1'b0;
    end else if (i_flush) begin
      pending          <= 1'b0;
      pending_mask     <= '0;
      overflow_sticky  <= 1'b0;
    end else if (i_initialize || snapshot_fire) begin
      pending          <= 1'b0;
      pending_mask     <= '0;
      overflow_sticky  <= 1'b0;
    end else begin
      if (|lane_overflow) begin
        overflow_sticky <= 1'b1;
      end

      pending <= issue_fire;
      if (issue_fire) begin
        pending_group <= i_issue_base[3];
        pending_mask  <= i_issue_mask;
      end
    end
  end

  //! 3. Output Generation
  //! --------------------

  assign o_issue_ready = issue_ready;
  assign o_snapshot_valid = snapshot_valid;
  assign o_pending = pending;
  assign o_snapshot_overflow = overflow_sticky || (|lane_overflow);

  for (genvar lane = 0; lane < p_lane_count; lane++) begin : g_snapshot_output
    assign snapshot_accum[lane] = (pending && pending_mask[lane] && !pending_group) ?
        pending_mac_sum[lane][31:0] : accum[lane];
    assign snapshot_accum[lane + p_lane_count] =
        (pending && pending_mask[lane] && pending_group) ?
        pending_mac_sum[lane][31:0] : accum[lane + p_lane_count];

    assign snapshot_sum[lane] = bias[lane] +
        {{32{snapshot_accum[lane][31]}}, snapshot_accum[lane]};
    assign snapshot_sum[lane + p_lane_count] =
        bias[lane + p_lane_count] +
        {{32{snapshot_accum[lane + p_lane_count][31]}},
         snapshot_accum[lane + p_lane_count]};
    assign o_snapshot_data[64 * lane +: 64] = snapshot_sum[lane];
    assign o_snapshot_data[64 * (lane + p_lane_count) +: 64] =
        snapshot_sum[lane + p_lane_count];
  end

endmodule
`default_nettype wire
