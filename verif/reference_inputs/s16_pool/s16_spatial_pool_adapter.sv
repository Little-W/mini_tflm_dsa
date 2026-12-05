// SPDX-License-Identifier: Apache-2.0
`default_nettype none
// 在空间池化结果提交前检查窗口响应覆盖，并复用外部通道累加状态。
// 每个窗口开始前，调用方必须确保没有该窗口或其他窗口的预取请求在途。
module s16_spatial_pool_adapter #(
  parameter int unsigned p_channels=16,
  parameter int unsigned p_window_lanes=8,
  parameter int unsigned p_slots=4,
  parameter int unsigned p_slot_width=p_slots>1 ? $clog2(p_slots) : 1,
  parameter int unsigned p_max_taps=256,
  parameter int unsigned p_count_width=$clog2(p_max_taps+1),
  parameter int unsigned p_tag_width=5,
  parameter int unsigned p_dividers=4,
  parameter int unsigned p_pending_width=$clog2(p_slots+1)
) (
  input wire logic clk, // 工作时钟。
  input wire logic rst_n, // 低有效异步复位。
  input wire logic i_enable, // 允许接收窗口和推进池化完成计算。
  input wire logic i_flush, // 撤销窗口及全部尚未接收的结果。
  input wire logic i_window_valid, // 新输出窗口开始请求。
  output logic o_window_ready, // 当前时钟沿能够接收新窗口。
  input wire logic [p_channels-1:0] i_active, // 本窗口活动通道掩码。
  input wire logic i_window_seal, // 当前窗口的所有读取请求均已发出。
  input wire logic i_request_fire, // 当前时钟沿接收空间窗口读取请求。
  input wire logic [p_slot_width-1:0] i_request_slot, // 请求分配的槽位。
  input wire logic i_response_fire, // 当前时钟沿接收空间窗口响应拍。
  input wire logic [p_slot_width-1:0] i_response_slot, // 响应对应槽位。
  input wire logic [31:0] i_response_column, // 响应拍的起始通道列号。
  input wire logic [p_window_lanes-1:0] i_response_mask, // 本拍各元素的有效位。
  input wire logic i_response_last, // 当前响应拍为该读取请求的末拍。
  input wire logic i_response_error, // 当前响应报告读取错误。
  input wire logic i_finish_valid, // 当前通道的完成请求有效。
  output logic o_finish_ready, // 当前时钟沿能够接收该完成请求。
  input wire logic i_finish_last, // 当前请求是本输出窗口最后一个通道。
  input wire logic i_average, // 一为平均池化，零为最大池化。
  input wire logic signed [31:0] i_value, // 外部通道累加和或最大值。
  input wire logic [p_count_width-1:0] i_valid_taps, // 已检查窗口的有效位置数量。
  input wire logic signed [15:0] i_activation_min, // 激活下限。
  input wire logic signed [15:0] i_activation_max, // 激活上限。
  input wire logic [p_tag_width-1:0] i_tag, // 当前通道标签。
  output logic o_valid, // 最早未接收的完成结果有效。
  input wire logic i_ready, // 调用方能够接收完成结果。
  output logic signed [15:0] o_data, // 当前通道的结果。
  output logic [p_tag_width-1:0] o_tag, // 当前结果对应的标签。
  output logic o_error, // 空窗口、数量异常或读取覆盖失败。
  output logic o_fault, // 请求槽位或响应覆盖发生故障，调用方应排空并清除。
  output logic o_busy // 存在未结束的窗口或待接收结果。
);
  logic window_open, sealed, coverage_fault;
  logic [p_channels-1:0] active_q;
  logic [p_pending_width-1:0] pending;
  logic coverage_done, coverage_error, protocol_error;
  logic [p_slot_width-1:0] coverage_slot;
  logic finish_ready, finish_busy, can_finish, finish_fire;
  logic window_start_fire, window_active;
  logic [p_count_width-1:0] safe_taps;

  assign o_window_ready = i_enable && !i_flush && !window_open && !finish_busy && pending=='0;
  assign window_start_fire = i_window_valid && o_window_ready;
  assign window_active = window_open || window_start_fire;
  // 最后一拍覆盖结果在下一时钟沿保存，完成请求必须等待该结果。
  assign can_finish = window_open && sealed && pending=='0 && !coverage_done &&
      !i_request_fire && !i_response_fire && !protocol_error;
  assign o_finish_ready = can_finish && finish_ready;
  assign finish_fire = i_finish_valid && o_finish_ready;
  assign o_busy = window_open || finish_busy || pending!='0;
  assign o_fault = coverage_fault || protocol_error;
  assign safe_taps = coverage_fault ? '0 : i_valid_taps;

  s16_window_coverage #(.p_channels(p_channels),.p_lanes(p_window_lanes),
      .p_slots(p_slots),.p_slot_width(p_slot_width)) u_coverage (
    .clk(clk),.rst_n(rst_n),.i_flush(i_flush),
    .i_request_fire(window_active && i_request_fire),.i_request_slot(i_request_slot),
    .i_active(window_start_fire ? i_active : active_q),
    .i_response_fire(window_active && i_response_fire),.i_response_slot(i_response_slot),
    .i_column(i_response_column),.i_mask(i_response_mask),.i_last(i_response_last),
    .i_response_error(i_response_error),.o_done_valid(coverage_done),.o_done_slot(coverage_slot),
    .o_done_error(coverage_error),.o_protocol_error(protocol_error));
  s16_pool_shared_finish #(.p_max_taps(p_max_taps),.p_count_width(p_count_width),
      .p_tag_width(p_tag_width),.p_dividers(p_dividers)) u_finish (
    .clk(clk),.rst_n(rst_n),.i_enable(i_enable),.i_flush(i_flush),
    .i_valid(i_finish_valid && can_finish),.o_ready(finish_ready),.i_average(i_average),
    .i_value(i_value),.i_valid_taps(safe_taps),.i_activation_min(i_activation_min),
    .i_activation_max(i_activation_max),.i_tag(i_tag),.o_valid(o_valid),.i_ready(i_ready),
    .o_busy(finish_busy),.o_data(o_data),.o_tag(o_tag),.o_error(o_error));

  // 封口后不允许再接收读取请求；覆盖错误保持到窗口结束或清除。
  always_ff @(posedge clk or negedge rst_n) begin
    if(!rst_n) begin
      window_open<=1'b0; sealed<=1'b0; coverage_fault<=1'b0; active_q<='0; pending<='0;
    end else if(i_flush) begin
      window_open<=1'b0; sealed<=1'b0; coverage_fault<=1'b0; pending<='0;
    end else begin
      if(window_start_fire) begin
        window_open<=1'b1; sealed<=1'b0; coverage_fault<=!(|i_active); active_q<=i_active;
      end
      if(window_active && i_window_seal) sealed<=1'b1;
      if(window_open && ((sealed && i_request_fire) || protocol_error || (coverage_done && coverage_error)))
        coverage_fault<=1'b1;
      case ({window_active && i_request_fire, coverage_done})
        2'b10: if(pending < p_pending_width'(p_slots)) pending<=pending+1'b1; else coverage_fault<=1'b1;
        2'b01: if(pending != '0) pending<=pending-1'b1; else coverage_fault<=1'b1;
        default: ;
      endcase
      if(finish_fire && i_finish_last) window_open<=1'b0;
    end
  end
endmodule
`default_nettype wire
