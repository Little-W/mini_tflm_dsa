// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none
// 多个平均池化运算单元交错工作，按请求接收顺序输出结果。
module s16_avg_pool_parallel #(
  parameter int unsigned p_max_taps = 256,
  parameter int unsigned p_count_width = $clog2(p_max_taps+1),
  parameter int unsigned p_lanes = 4,
  parameter bit p_pipeline = 1'b1,
  localparam int unsigned p_lane_width = p_lanes > 1 ? $clog2(p_lanes) : 1
) (
  input wire logic clk, rst_n, i_enable, i_abort, i_valid,
  output logic o_ready,
  input wire logic signed [31:0] i_sum,
  input wire logic [p_count_width-1:0] i_count,
  input wire logic signed [15:0] i_activation_min, i_activation_max,
  output logic o_valid,
  input wire logic i_ready,
  output logic o_busy,
  output logic signed [15:0] o_data,
  output logic o_error
);
  logic [p_lane_width-1:0] head, tail;
  logic [p_lanes-1:0] lane_ready, lane_valid, lane_busy, lane_error;
  logic signed [15:0] lane_data [p_lanes];

  assign o_ready = !i_abort && lane_ready[tail];
  assign o_valid = !i_abort && lane_valid[head];
  assign o_busy = |lane_busy;
  assign o_data = lane_data[head];
  assign o_error = lane_error[head];
  for (genvar lane = 0; lane < p_lanes; lane++) begin : g_lane
    if (p_pipeline) begin : g_pipelined
      s16_avg_pool_pipelined #(.p_max_taps(p_max_taps), .p_count_width(p_count_width)) u_divider (
        .clk(clk), .rst_n(rst_n), .i_enable(i_enable), .i_abort(i_abort),
        .i_valid(i_valid && (tail == p_lane_width'(lane))), .o_ready(lane_ready[lane]),
        .i_sum(i_sum), .i_count(i_count), .i_activation_min(i_activation_min),
        .i_activation_max(i_activation_max), .o_valid(lane_valid[lane]),
        .i_ready(i_ready && (head == p_lane_width'(lane))), .o_busy(lane_busy[lane]),
        .o_data(lane_data[lane]), .o_error(lane_error[lane])
      );
    end else begin : g_basic
      s16_avg_pool_divider #(.p_max_taps(p_max_taps), .p_count_width(p_count_width)) u_divider (
        .clk(clk), .rst_n(rst_n), .i_enable(i_enable), .i_abort(i_abort),
        .i_valid(i_valid && (tail == p_lane_width'(lane))), .o_ready(lane_ready[lane]),
        .i_sum(i_sum), .i_count(i_count), .i_activation_min(i_activation_min),
        .i_activation_max(i_activation_max), .o_valid(lane_valid[lane]),
        .i_ready(i_ready && (head == p_lane_width'(lane))), .o_busy(lane_busy[lane]),
        .o_data(lane_data[lane]), .o_error(lane_error[lane])
      );
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      head <= '0;
      tail <= '0;
    end else if (i_abort) begin
      head <= '0;
      tail <= '0;
    end else begin
      if (i_valid && o_ready)
        tail <= (tail == p_lane_width'(p_lanes-1)) ? '0 : tail + 1'b1;
      if (o_valid && i_ready)
        head <= (head == p_lane_width'(p_lanes-1)) ? '0 : head + 1'b1;
    end
  end
endmodule
`default_nettype wire
