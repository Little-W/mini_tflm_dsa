// SPDX-License-Identifier: Apache-2.0
`default_nettype none
// 按请求槽位检查窗口响应中的活动通道是否各出现一次。
module s16_window_coverage #(
  parameter int unsigned p_channels = 16,
  parameter int unsigned p_lanes = 8,
  parameter int unsigned p_slots = 4,
  parameter int unsigned p_slot_width = p_slots > 1 ? $clog2(p_slots) : 1
) (
  input wire logic clk, // 工作时钟。
  input wire logic rst_n, // 低有效异步复位，清除全部槽位。
  input wire logic i_flush, // 清除全部在途覆盖记录。
  input wire logic i_request_fire, // 当前时钟沿接收一个窗口请求。
  input wire logic [p_slot_width-1:0] i_request_slot, // 新请求分配的槽位。
  input wire logic [p_channels-1:0] i_active, // 新请求需要覆盖的通道。
  input wire logic i_response_fire, // 当前时钟沿接收一个窗口响应拍。
  input wire logic [p_slot_width-1:0] i_response_slot, // 响应所属槽位。
  input wire logic [31:0] i_column, // 响应拍第零通道的相对列号。
  input wire logic [p_lanes-1:0] i_mask, // 本拍各元素的有效位。
  input wire logic i_last, // 当前拍是该槽位的最后响应。
  input wire logic i_response_error, // 当前响应报告读取错误。
  output logic o_done_valid, // 上一时钟沿完成了一个响应。
  output logic [p_slot_width-1:0] o_done_slot, // 完成响应所属的槽位。
  output logic o_done_error, // 槽位异常、重复、遗漏、越界或读取错误。
  output logic o_protocol_error // 已占用槽位又收到未完成的同槽位请求。
);
  logic [p_channels-1:0] expected [p_slots], seen [p_slots];
  logic [p_slots-1:0] open_slot, error_slot;
  logic same_slot, response_had_open;
  logic [p_channels-1:0] response_expected, response_seen, beat_mask, merged_mask;
  logic invalid_element, duplicate_element, response_fault;

  // 同拍完成旧请求并接收新请求时，响应始终使用旧请求的覆盖记录。
  assign same_slot = i_request_fire && i_request_slot == i_response_slot;
  assign response_had_open = open_slot[i_response_slot];
  always_comb begin
    response_expected = '0;
    response_seen = '0;
    if (response_had_open) begin
      response_expected = expected[i_response_slot];
      response_seen = seen[i_response_slot];
    end else if (same_slot) response_expected = i_active;
    beat_mask = '0;
    invalid_element = 1'b0;
    for (int lane=0; lane<p_lanes; lane++) begin
      case (i_mask[lane])
        1'b0: ;
        1'b1: case (^i_column)
          1'b0, 1'b1: begin
            if (({1'b0,i_column} + 33'(lane)) >= 33'(p_channels)) invalid_element = 1'b1;
            else if (!response_expected[i_column+32'(lane)]) invalid_element = 1'b1;
            else beat_mask[i_column+32'(lane)] = 1'b1;
          end
          default: invalid_element = 1'b1;
        endcase
        default: invalid_element = 1'b1;
      endcase
    end
    merged_mask = response_seen | beat_mask;
    duplicate_element = |(response_seen & beat_mask);
    response_fault = invalid_element || duplicate_element || i_response_error ||
        (!response_had_open && !same_slot) ||
        (response_had_open && error_slot[i_response_slot]);
  end

  // 完成拍输出一次检查结果；请求和响应可来自不同槽位并同时发生。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      open_slot <= '0;
      error_slot <= '0;
      o_done_valid <= 1'b0;
      o_done_slot <= '0;
      o_done_error <= 1'b0;
      o_protocol_error <= 1'b0;
      for (int slot=0; slot<p_slots; slot++) begin
        expected[slot] <= '0;
        seen[slot] <= '0;
      end
    end else if (i_flush) begin
      open_slot <= '0;
      error_slot <= '0;
      o_done_valid <= 1'b0;
      o_protocol_error <= 1'b0;
    end else begin
      o_done_valid <= 1'b0;
      o_protocol_error <= 1'b0;
      if (i_request_fire) begin
        if (open_slot[i_request_slot] &&
            !(i_response_fire && same_slot && i_last)) begin
          error_slot[i_request_slot] <= 1'b1;
          o_protocol_error <= 1'b1;
        end else begin
          expected[i_request_slot] <= i_active;
          seen[i_request_slot] <= '0;
          error_slot[i_request_slot] <= 1'b0;
          open_slot[i_request_slot] <= 1'b1;
        end
      end
      if (i_response_fire) begin
        if (i_last) begin
          o_done_valid <= 1'b1;
          o_done_slot <= i_response_slot;
          o_done_error <= response_fault || (merged_mask != response_expected) || !(|response_expected);
          if (!(same_slot && response_had_open)) open_slot[i_response_slot] <= 1'b0;
        end else if (!(same_slot && response_had_open)) begin
          seen[i_response_slot] <= merged_mask;
          error_slot[i_response_slot] <= response_fault;
        end
      end
    end
  end
endmodule
`default_nettype wire
