// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none
// 使用外部通道累加器及共享有效位置数，按顺序完成十六位池化结果。
module s16_pool_shared_finish #(
  parameter int unsigned p_max_taps = 256,
  parameter int unsigned p_count_width = $clog2(p_max_taps+1),
  parameter int unsigned p_tag_width = 5,
  parameter int unsigned p_dividers = 4,
  localparam int unsigned p_pointer_width = p_dividers > 1 ? $clog2(p_dividers) : 1,
  localparam int unsigned p_pending_width = $clog2(p_dividers+1)
) (
  input wire logic clk, rst_n, i_enable, i_flush, i_valid,
  output logic o_ready,
  input wire logic i_average,
  input wire logic signed [31:0] i_value,
  input wire logic [p_count_width-1:0] i_valid_taps,
  input wire logic signed [15:0] i_activation_min, i_activation_max,
  input wire logic [p_tag_width-1:0] i_tag,
  output logic o_valid,
  input wire logic i_ready,
  output logic o_busy,
  output logic signed [15:0] o_data,
  output logic [p_tag_width-1:0] o_tag,
  output logic o_error
);
  logic mode_average;
  logic [p_pending_width-1:0] pending;
  logic [p_pointer_width-1:0] head, tail;
  logic [p_tag_width-1:0] tags [p_dividers];
  logic divider_ready, divider_valid, divider_busy, divider_error;
  logic signed [15:0] divider_data;
  logic max_valid, max_error;
  logic signed [15:0] max_data;
  logic [p_tag_width-1:0] max_tag;
  logic mode_allowed, request_fire, result_fire;
  logic signed [31:0] max_clamped;

  assign mode_allowed = (pending == '0) || (mode_average == i_average);
  assign o_busy = pending != '0;
  assign o_ready = !i_flush && i_enable && mode_allowed &&
      (i_average ? (divider_ready && pending < p_pending_width'(p_dividers)) :
                   (!max_valid || i_ready));
  assign o_valid = !i_flush && ((pending != '0) && (mode_average ? divider_valid : max_valid));
  assign o_data = mode_average ? divider_data : max_data;
  assign o_tag = mode_average ? tags[head] : max_tag;
  assign o_error = mode_average ? divider_error : max_error;
  assign request_fire = i_valid && o_ready;
  assign result_fire = o_valid && i_ready;

  always_comb begin
    max_clamped = i_value;
    if (i_value < $signed({{16{i_activation_min[15]}},i_activation_min}))
      max_clamped = $signed({{16{i_activation_min[15]}},i_activation_min});
    if (max_clamped > $signed({{16{i_activation_max[15]}},i_activation_max}))
      max_clamped = $signed({{16{i_activation_max[15]}},i_activation_max});
  end

  s16_avg_pool_parallel #(.p_max_taps(p_max_taps), .p_count_width(p_count_width),
      .p_lanes(p_dividers), .p_pipeline(1'b1)) u_average (
    .clk(clk), .rst_n(rst_n), .i_enable(i_enable), .i_abort(i_flush),
    .i_valid(i_valid && i_average && mode_allowed && pending < p_pending_width'(p_dividers)),
    .o_ready(divider_ready), .i_sum(i_value), .i_count(i_valid_taps),
    .i_activation_min(i_activation_min), .i_activation_max(i_activation_max),
    .o_valid(divider_valid), .i_ready(i_ready && mode_average && pending != '0),
    .o_busy(divider_busy), .o_data(divider_data), .o_error(divider_error)
  );

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      mode_average <= 1'b0;
      pending <= '0;
      head <= '0;
      tail <= '0;
      max_valid <= 1'b0;
      max_error <= 1'b0;
      max_data <= '0;
      max_tag <= '0;
    end else if (i_flush) begin
      pending <= '0;
      head <= '0;
      tail <= '0;
      max_valid <= 1'b0;
    end else begin
      case ({request_fire, result_fire})
        2'b10: pending <= pending + 1'b1;
        2'b01: pending <= pending - 1'b1;
        default: ;
      endcase
      if (request_fire) begin
        if (pending == '0) mode_average <= i_average;
        if (i_average) begin
          tags[tail] <= i_tag;
          tail <= tail == p_pointer_width'(p_dividers-1) ? '0 : tail + 1'b1;
        end else begin
          max_valid <= 1'b1;
          max_error <= (i_valid_taps == '0) || (i_valid_taps > p_count_width'(p_max_taps));
          max_data <= ((i_valid_taps == '0) || (i_valid_taps > p_count_width'(p_max_taps))) ?
              16'sd0 : max_clamped[15:0];
          max_tag <= i_tag;
        end
      end
      if (result_fire) begin
        if (mode_average) head <= head == p_pointer_width'(p_dividers-1) ? '0 : head + 1'b1;
        else if (!(request_fire && !i_average)) max_valid <= 1'b0;
      end
    end
  end
endmodule
`default_nettype wire
