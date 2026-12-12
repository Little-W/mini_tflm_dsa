// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none
// 普通空间池化复用输入槽位检查和外部通道累加器，按通道顺序输出结果。
// 调用方在任务排空前保持 i_task_active，并在切换任务前清除槽位检查状态。
module s16_spatial_pool_control #(
  parameter int unsigned p_channels=16,
  parameter int unsigned p_window_lanes=8,
  parameter int unsigned p_slots=4,
  parameter int unsigned p_slot_width=p_slots>1 ? $clog2(p_slots) : 1,
  localparam int unsigned p_index_width=p_channels>1 ? $clog2(p_channels) : 1,
  parameter int unsigned p_position_width=32,
  parameter int unsigned p_window_tag_width=1,
  parameter int unsigned p_max_taps=256,
  parameter int unsigned p_count_width=$clog2(p_max_taps+1),
  parameter int unsigned p_dividers=4
) (
  input wire logic clk, rst_n, i_enable, i_flush, i_task_active, i_global_pool,
  output logic o_software_fallback,
  input wire logic i_request_fire,
  input wire logic [p_slot_width-1:0] i_request_slot,
  input wire logic [p_position_width-1:0] i_request_position,
  input wire logic [p_channels-1:0] i_request_active,
  input wire logic i_response_fire,
  input wire logic [p_slot_width-1:0] i_response_slot,
  input wire logic [31:0] i_response_column,
  input wire logic [p_window_lanes-1:0] i_response_mask,
  input wire logic i_response_last, i_response_error, i_consume_fire,
  input wire logic [p_slot_width-1:0] i_consume_slot,
  input wire logic [p_position_width-1:0] i_consume_position,
  output logic o_consume_allow, o_task_error,
  input wire logic i_finish_start_valid,
  output logic o_finish_start_ready,
  input wire logic [p_channels-1:0] i_finish_active,
  input wire logic i_average,
  input wire logic [p_count_width-1:0] i_valid_taps,
  input wire logic signed [15:0] i_activation_min, i_activation_max,
  input wire logic [p_window_tag_width-1:0] i_window_tag,
  output logic [p_index_width-1:0] o_acc_read_index,
  input wire logic signed [31:0] i_acc_read_data,
  output logic o_valid,
  input wire logic i_ready,
  output logic signed [15:0] o_data,
  output logic [p_window_tag_width+p_index_width-1:0] o_tag,
  output logic o_last, o_error, o_busy
);
  logic coverage_ok, coverage_fault;
  logic issuing, finish_busy, finish_ready;
  logic [p_channels-1:0] active_q;
  logic [p_index_width-1:0] index_q, last_index, next_index;
  logic [p_count_width-1:0] taps_q;
  logic average_q, empty_q, has_next;
  logic signed [15:0] min_q,max_q;
  logic [p_window_tag_width-1:0] window_tag_q;

  assign o_software_fallback = i_task_active && i_global_pool;
  assign o_consume_allow = i_task_active && !i_global_pool && coverage_ok && !coverage_fault;
  assign o_task_error = coverage_fault;
  assign o_busy = issuing || finish_busy;
  assign o_finish_start_ready = i_enable && i_task_active && !i_global_pool &&
      !i_flush && !coverage_fault && !o_busy;
  assign o_acc_read_index = index_q;
  assign o_last = empty_q || o_tag[p_index_width-1:0] == last_index;
  always_comb begin
    next_index='0; has_next=1'b0;
    for(int lane=0;lane<p_channels;lane++)
      if(active_q[lane] && lane>int'(index_q) && !has_next) begin
        next_index=p_index_width'(lane); has_next=1'b1;
      end
  end

  s16_prefetch_coverage #(.p_channels(p_channels),.p_lanes(p_window_lanes),
      .p_slots(p_slots),.p_slot_width(p_slot_width),.p_position_width(p_position_width)) u_prefetch (
    .clk(clk),.rst_n(rst_n),.i_flush(i_flush),
    .i_request_fire(i_task_active && !i_global_pool && i_request_fire),
    .i_request_slot(i_request_slot),.i_request_position(i_request_position),.i_active(i_request_active),
    .i_response_fire(i_task_active && !i_global_pool && i_response_fire),
    .i_response_slot(i_response_slot),.i_response_column(i_response_column),
    .i_response_mask(i_response_mask),.i_response_last(i_response_last),.i_response_error(i_response_error),
    .i_consume_fire(i_task_active && !i_global_pool && i_consume_fire),
    .i_consume_slot(i_consume_slot),.i_consume_position(i_consume_position),
    .o_consume_ok(coverage_ok),.o_fault(coverage_fault));
  s16_pool_shared_finish #(.p_max_taps(p_max_taps),.p_count_width(p_count_width),
      .p_tag_width(p_window_tag_width+p_index_width),.p_dividers(p_dividers)) u_finish (
    .clk(clk),.rst_n(rst_n),.i_enable(i_enable),.i_flush(i_flush || coverage_fault),
    .i_valid(issuing),.o_ready(finish_ready),.i_average(average_q),.i_value(i_acc_read_data),
    .i_valid_taps(empty_q ? '0 : taps_q),.i_activation_min(min_q),.i_activation_max(max_q),
    .i_tag({window_tag_q,index_q}),.o_valid(o_valid),.i_ready(i_ready),.o_busy(finish_busy),
    .o_data(o_data),.o_tag(o_tag),.o_error(o_error));

  always_ff @(posedge clk or negedge rst_n) begin
    if(!rst_n) begin
      issuing<=1'b0; active_q<='0; index_q<='0; last_index<='0; taps_q<='0;
      average_q<=1'b0;empty_q<=1'b0;min_q<='0;max_q<='0;window_tag_q<='0;
    end else if(i_flush || coverage_fault) begin
      issuing<=1'b0;
    end else begin
      if(i_finish_start_valid && o_finish_start_ready) begin
        issuing<=1'b1; active_q<=i_finish_active; taps_q<=i_valid_taps;
        average_q<=i_average;empty_q<=!(|i_finish_active) || i_valid_taps=='0;
        min_q<=i_activation_min;max_q<=i_activation_max;window_tag_q<=i_window_tag;
        index_q<='0;last_index<='0;
        for(int lane=p_channels-1;lane>=0;lane--)
          if(i_finish_active[lane]) index_q<=p_index_width'(lane);
        for(int lane=0;lane<p_channels;lane++)
          if(i_finish_active[lane]) last_index<=p_index_width'(lane);
      end else if(issuing && finish_ready) begin
        if(empty_q || !has_next) issuing<=1'b0;
        else index_q<=next_index;
      end
    end
  end
endmodule
`default_nettype wire
