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
  logic signed [23:0] product [p_lane_count];
  logic signed [63:0] bias [p_group_count];
  logic signed [63:0] snapshot_sum [p_group_count];
  logic signed [31:0] snapshot_accum [p_group_count];

  logic signed [23:0] issue_product [p_lane_count];
  logic signed [31:0] issue_accum_base [p_lane_count];
  logic signed [32:0] issue_mac_sum [p_lane_count];
  logic signed [32:0] pending_sum [p_lane_count];
  logic signed [31:0] fallback_accum_base [p_lane_count];
  logic signed [31:0] fallback_sum [p_lane_count];
  logic [p_lane_count-1:0] lane_overflow;
  logic [p_lane_count-1:0] fallback_overflow;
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

  for (genvar lane = 0; lane < p_lane_count; lane++) begin : g_lane
    // Capture the signed 16-by-8 product for the next pending operation.
    assign issue_product[lane] =
        $signed(i_activation[16 * lane +: 16]) *
        $signed(i_weight[8 * lane +: 8]);

    // Forward the current pending sum when the next issue targets the same
    // group and lane, matching the accumulator value after the current edge.
    always_comb begin
      issue_accum_base[lane] = i_issue_base[3] ?
          accum[lane + p_lane_count] : accum[lane];
      if (pending && pending_mask[lane] && (pending_group == i_issue_base[3])) begin
        issue_accum_base[lane] = pending_sum[lane][31:0];
      end
    end

    // Combine the signed product and accumulator base at the pending register.
    assign issue_mac_sum[lane] =
        {{1{issue_accum_base[lane][31]}}, issue_accum_base[lane]} +
        {{9{issue_product[lane][23]}}, issue_product[lane]};

    assign fallback_accum_base[lane] = pending_group ?
        accum[lane + p_lane_count] : accum[lane];
    assign fallback_sum[lane] = fallback_accum_base[lane] +
        {{8{product[lane][23]}}, product[lane]};
    assign fallback_overflow[lane] =
        (fallback_accum_base[lane][31] == product[lane][23]) &&
        (fallback_sum[lane][31] != fallback_accum_base[lane][31]);

    // Compute the pending overflow flag from the registered sum. The default
    // branch retains reference behavior when the pending control is X or Z.
    always_comb begin
      case (pending)
        1'b0: lane_overflow[lane] = 1'b0;
        1'b1: begin
          lane_overflow[lane] = pending_mask[lane] &&
              (pending_sum[lane][32] != pending_sum[lane][31]);
        end
        default: begin
          lane_overflow[lane] = pending && pending_mask[lane] &&
              fallback_overflow[lane];
        end
      endcase
    end
  end

  //! 2. Register Update
  //! ------------------

  // Capture the signed 33-bit sum so its overflow and low 32-bit result are
  // available together in the original pending cycle.
  for (genvar lane = 0; lane < p_lane_count; lane++) begin : g_accumulator_update
    // Preserve initialization, snapshot-consumption, and pending-commit priority.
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
            accum[lane + p_lane_count] <= pending_sum[lane][31:0];
          end else begin
            accum[lane] <= pending_sum[lane][31:0];
          end
        end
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
        pending_group    <= i_issue_base[3];
        pending_mask     <= i_issue_mask;
        for (int lane = 0; lane < p_lane_count; lane++) begin
          pending_sum[lane] <= issue_mac_sum[lane];
          product[lane] <= issue_product[lane];
        end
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
    // Select committed or pending data for each snapshot group, retaining the
    // four-state fallback for an unknown pending control.
    always_comb begin
      case (pending)
        1'b0: begin
          snapshot_accum[lane] = accum[lane];
          snapshot_accum[lane + p_lane_count] = accum[lane + p_lane_count];
        end
        1'b1: begin
          snapshot_accum[lane] = pending_mask[lane] && !pending_group ?
              pending_sum[lane][31:0] : accum[lane];
          snapshot_accum[lane + p_lane_count] =
              pending_mask[lane] && pending_group ?
              pending_sum[lane][31:0] : accum[lane + p_lane_count];
        end
        default: begin
          snapshot_accum[lane] = pending && pending_mask[lane] &&
              !pending_group ? fallback_sum[lane] : accum[lane];
          snapshot_accum[lane + p_lane_count] = pending &&
              pending_mask[lane] && pending_group ? fallback_sum[lane] :
              accum[lane + p_lane_count];
        end
      endcase
    end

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
