// SPDX-License-Identifier: Apache-2.0
`default_nettype none
// 按请求槽位和输出位置保存预取覆盖检查结果，直到该槽位被消费。
module s16_prefetch_coverage #(
  parameter int unsigned p_channels=16,
  parameter int unsigned p_lanes=8,
  parameter int unsigned p_slots=4,
  parameter int unsigned p_slot_width=p_slots>1 ? $clog2(p_slots) : 1,
  parameter int unsigned p_position_width=32
) (
  input wire logic clk, // 工作时钟。
  input wire logic rst_n, // 低有效异步复位。
  input wire logic i_flush, // 撤销全部在途和已完成的检查结果。
  input wire logic i_request_fire, // 请求被接收。
  input wire logic [p_slot_width-1:0] i_request_slot, // 请求使用的输入槽位。
  input wire logic [p_position_width-1:0] i_request_position, // 请求所属输出位置。
  input wire logic [p_channels-1:0] i_active, // 请求所需的活动通道。
  input wire logic i_response_fire, // 接收一个响应拍。
  input wire logic [p_slot_width-1:0] i_response_slot, // 响应对应的输入槽位。
  input wire logic [31:0] i_response_column, // 响应拍起始通道列号。
  input wire logic [p_lanes-1:0] i_response_mask, // 当前响应拍有效元素。
  input wire logic i_response_last, // 当前响应拍为该请求的末拍。
  input wire logic i_response_error, // 响应报告读取错误。
  input wire logic i_consume_fire, // 当前输入槽位的最后一个通道组已消费。
  input wire logic [p_slot_width-1:0] i_consume_slot, // 当前消费的槽位。
  input wire logic [p_position_width-1:0] i_consume_position, // 当前消费的输出位置。
  output logic o_consume_ok, // 当前消费与已完成的正确覆盖检查相符。
  output logic o_fault // 协议、覆盖或消费错误，保持至复位或清除。
);
  logic [p_position_width-1:0] requested_position [p_slots], completed_position [p_slots];
  logic [p_slots-1:0] requested_valid, completed_valid, completed_error;
  logic [p_position_width-1:0] response_position_q;
  logic response_owner_valid_q;
  logic coverage_valid, coverage_error, protocol_error;
  logic [p_slot_width-1:0] coverage_slot;
  logic use_new_completion, consume_valid, consume_error;
  logic [p_position_width-1:0] consume_position;

  s16_window_coverage #(.p_channels(p_channels),.p_lanes(p_lanes),
      .p_slots(p_slots),.p_slot_width(p_slot_width)) u_coverage (
    .clk(clk),.rst_n(rst_n),.i_flush(i_flush),.i_request_fire(i_request_fire),
    .i_request_slot(i_request_slot),.i_active(i_active),.i_response_fire(i_response_fire),
    .i_response_slot(i_response_slot),.i_column(i_response_column),.i_mask(i_response_mask),
    .i_last(i_response_last),.i_response_error(i_response_error),.o_done_valid(coverage_valid),
    .o_done_slot(coverage_slot),.o_done_error(coverage_error),.o_protocol_error(protocol_error));

  // 响应末拍后的下一周期可直接消费检查结果，无需等待再次写入状态。
  assign use_new_completion = coverage_valid && coverage_slot == i_consume_slot;
  assign consume_valid = use_new_completion ? response_owner_valid_q : completed_valid[i_consume_slot];
  assign consume_error = use_new_completion ? coverage_error : completed_error[i_consume_slot];
  assign consume_position = use_new_completion ? response_position_q : completed_position[i_consume_slot];
  assign o_consume_ok = !i_flush && !o_fault && !protocol_error && consume_valid && !consume_error &&
      consume_position == i_consume_position;

  always_ff @(posedge clk or negedge rst_n) begin
    if(!rst_n) begin
      requested_valid<='0; completed_valid<='0; completed_error<='0;
      response_position_q<='0; response_owner_valid_q<=1'b0; o_fault<=1'b0;
      for(int slot=0;slot<p_slots;slot++) begin
        requested_position[slot]<='0; completed_position[slot]<='0;
      end
    end else if(i_flush) begin
      requested_valid<='0; completed_valid<='0; completed_error<='0;
      response_owner_valid_q<=1'b0; o_fault<=1'b0;
    end else begin
      o_fault<=o_fault || protocol_error || (coverage_valid && (coverage_error || !response_owner_valid_q)) ||
          (i_consume_fire && !o_consume_ok);
      // 末拍先读取旧请求的位置；同拍新请求可重新占用相同槽位。
      if(i_response_fire && i_response_last) begin
        response_owner_valid_q<=requested_valid[i_response_slot] ||
            (i_request_fire && i_request_slot==i_response_slot);
        response_position_q<=requested_valid[i_response_slot] ? requested_position[i_response_slot] :
            i_request_position;
        if(!(i_request_fire && i_request_slot==i_response_slot)) requested_valid[i_response_slot]<=1'b0;
      end
      if(i_request_fire) begin
        requested_valid[i_request_slot]<=!(i_response_fire && i_response_last &&
            i_request_slot==i_response_slot && !requested_valid[i_request_slot]);
        requested_position[i_request_slot]<=i_request_position;
        if(completed_valid[i_request_slot] &&
           !(i_consume_fire && i_consume_slot==i_request_slot)) o_fault<=1'b1;
      end
      if(i_consume_fire) completed_valid[i_consume_slot]<=1'b0;
      if(coverage_valid) begin
        if(completed_valid[coverage_slot] &&
           !(i_consume_fire && i_consume_slot==coverage_slot)) o_fault<=1'b1;
        if(!(i_consume_fire && i_consume_slot==coverage_slot && use_new_completion)) begin
          completed_valid[coverage_slot]<=1'b1;
          completed_position[coverage_slot]<=response_position_q;
          completed_error[coverage_slot]<=coverage_error || !response_owner_valid_q;
        end
      end
    end
  end
endmodule
`default_nettype wire
