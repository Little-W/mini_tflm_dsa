// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none
// 按请求槽位和输出位置保存预取覆盖检查结果，直到该槽位被消费。
module s16_prefetch_coverage #(
  parameter int unsigned p_channels=16,
  parameter int unsigned p_lanes=8,
  parameter int unsigned p_slots=4,
  parameter int unsigned p_slot_width=p_slots>1 ? $clog2(p_slots) : 1,
  parameter int unsigned p_position_width=32
) (
  input wire logic clk, rst_n, i_flush, i_request_fire,
  input wire logic [p_slot_width-1:0] i_request_slot,
  input wire logic [p_position_width-1:0] i_request_position,
  input wire logic [p_channels-1:0] i_active,
  input wire logic i_response_fire,
  input wire logic [p_slot_width-1:0] i_response_slot,
  input wire logic [31:0] i_response_column,
  input wire logic [p_lanes-1:0] i_response_mask,
  input wire logic i_response_last, i_response_error, i_consume_fire,
  input wire logic [p_slot_width-1:0] i_consume_slot,
  input wire logic [p_position_width-1:0] i_consume_position,
  output logic o_consume_ok, o_fault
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
