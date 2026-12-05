// SPDX-License-Identifier: Apache-2.0
`default_nettype none
// 普通空间池化复用输入槽位检查和外部通道累加器，按通道顺序输出结果。
// 调用方在任务排空前保持 i_task_active，并在切换任务前清除槽位检查状态。
module s16_spatial_pool_control #(
  parameter int unsigned p_channels=16,
  parameter int unsigned p_window_lanes=8,
  parameter int unsigned p_slots=4,
  parameter int unsigned p_slot_width=p_slots>1 ? $clog2(p_slots) : 1,
  parameter int unsigned p_index_width=p_channels>1 ? $clog2(p_channels) : 1,
  parameter int unsigned p_position_width=32,
  parameter int unsigned p_window_tag_width=1,
  parameter int unsigned p_max_taps=256,
  parameter int unsigned p_count_width=$clog2(p_max_taps+1),
  parameter int unsigned p_dividers=4
) (
  input wire logic clk, // 工作时钟。
  input wire logic rst_n, // 低有效异步复位。
  input wire logic i_enable, // 允许接收完成请求和推进计算。
  input wire logic i_flush, // 取消输入检查和完成结果。
  input wire logic i_task_active, // 当前任务使用十六位空间池化。
  input wire logic i_global_pool, // 当前任务请求全局池化。
  output logic o_software_fallback, // 当前配置应由软件执行。
  input wire logic i_request_fire, // 窗口读取请求已经接收。
  input wire logic [p_slot_width-1:0] i_request_slot, // 请求的输入槽位。
  input wire logic [p_position_width-1:0] i_request_position, // 请求所属输出位置。
  input wire logic [p_channels-1:0] i_request_active, // 请求所需的活动通道。
  input wire logic i_response_fire, // 窗口响应拍已经接收。
  input wire logic [p_slot_width-1:0] i_response_slot, // 响应所属槽位。
  input wire logic [31:0] i_response_column, // 当前响应拍的首个通道列号。
  input wire logic [p_window_lanes-1:0] i_response_mask, // 当前响应拍的有效元素。
  input wire logic i_response_last, // 当前响应拍结束该读取请求。
  input wire logic i_response_error, // 当前响应报告读取错误。
  input wire logic i_consume_fire, // 当前输入槽位已完成全部通道组计算。
  input wire logic [p_slot_width-1:0] i_consume_slot, // 当前消费的输入槽位。
  input wire logic [p_position_width-1:0] i_consume_position, // 当前计算的输出位置。
  output logic o_consume_allow, // 当前槽位覆盖完整且属于当前输出位置。
  output logic o_task_error, // 输入覆盖或槽位所有权错误，保持至清除。
  input wire logic i_finish_start_valid, // 当前像素累加结果可开始按通道读取。
  output logic o_finish_start_ready, // 当前时钟沿可接收完成请求。
  input wire logic [p_channels-1:0] i_finish_active, // 当前输出像素的活动通道。
  input wire logic i_average, // 一为平均池化，零为最大池化。
  input wire logic [p_count_width-1:0] i_valid_taps, // 本像素各活动通道共享的有效位置数。
  input wire logic signed [15:0] i_activation_min, // 激活下限。
  input wire logic signed [15:0] i_activation_max, // 激活上限。
  input wire logic [p_window_tag_width-1:0] i_window_tag, // 当前输出像素标签。
  output logic [p_index_width-1:0] o_acc_read_index, // 外部通道累加存储的读取通道。
  input wire logic signed [31:0] i_acc_read_data, // 当前通道的累加和或最大值。
  output logic o_valid, // 输出结果有效。
  input wire logic i_ready, // 调用方能够接收当前结果。
  output logic signed [15:0] o_data, // 完成舍入与限幅的当前通道结果。
  output logic [p_window_tag_width+p_index_width-1:0] o_tag, // 像素标签及通道号。
  output logic o_last, // 当前结果是该像素最后一个结果。
  output logic o_error, // 空窗口或有效位置数超出上限。
  output logic o_busy // 正在提交通道请求或等待结果接收。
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

  // 同一任务只有一个像素处于完成阶段，外部累加器保持到各通道请求被接收。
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
