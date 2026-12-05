// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none
// 按请求槽位检查窗口响应中的活动通道是否各出现一次。
module s16_window_coverage #(
  parameter int unsigned p_channels = 16,
  parameter int unsigned p_lanes = 8,
  parameter int unsigned p_slots = 4,
  parameter int unsigned p_slot_width = p_slots > 1 ? $clog2(p_slots) : 1
) (
  input wire logic clk, rst_n, i_flush, i_request_fire,
  input wire logic [p_slot_width-1:0] i_request_slot,
  input wire logic [p_channels-1:0] i_active,
  input wire logic i_response_fire,
  input wire logic [p_slot_width-1:0] i_response_slot,
  input wire logic [31:0] i_column,
  input wire logic [p_lanes-1:0] i_mask,
  input wire logic i_last, i_response_error,
  output logic o_done_valid,
  output logic [p_slot_width-1:0] o_done_slot,
  output logic o_done_error, o_protocol_error
);
  logic [p_channels-1:0] expected [p_slots], seen [p_slots];
  logic [p_slots-1:0] open_slot, error_slot;
  logic same_slot, response_had_open;
  logic [p_channels-1:0] response_expected, response_seen, beat_mask, merged_mask;
  logic invalid_element, duplicate_element, response_fault;
  logic [p_lanes-1:0] lane_invalid;
  logic [p_channels-1:0] lane_mask [p_lanes];

  assign same_slot = i_request_fire && i_request_slot == i_response_slot;
  assign response_had_open = open_slot[i_response_slot];
  // 各输入通道并行比较固定的输出通道位置。
  for (genvar lane = 0; lane < p_lanes; lane++) begin : g_lane_decode
    always_comb begin
      lane_mask[lane] = '0;
      lane_invalid[lane] = 1'b0;
      case (i_mask[lane])
        1'b0: ;
        1'b1: case (^i_column)
          1'b0, 1'b1: begin
            lane_invalid[lane] = 1'b1;
            for (int channel = 0; channel < p_channels; channel++) begin
              if ((channel >= lane) && (i_column == 32'(channel - lane))) begin
                if (!response_expected[channel]) begin
                  lane_invalid[lane] = 1'b1;
                end else begin
                  lane_invalid[lane] = 1'b0;
                  lane_mask[lane][channel] = 1'b1;
                end
              end
            end
          end
          default: lane_invalid[lane] = 1'b1;
        endcase
        default: lane_invalid[lane] = 1'b1;
      endcase
    end
  end

  always_comb begin
    response_expected = '0;
    response_seen = '0;
    if (response_had_open) begin
      response_expected = expected[i_response_slot];
      response_seen = seen[i_response_slot];
    end else if (same_slot) response_expected = i_active;
    beat_mask = '0;
    invalid_element = |lane_invalid;
    for (int lane=0; lane<p_lanes; lane++) begin
      beat_mask = beat_mask | lane_mask[lane];
    end
    merged_mask = response_seen | beat_mask;
    duplicate_element = |(response_seen & beat_mask);
    response_fault = invalid_element || duplicate_element || i_response_error ||
        (!response_had_open && !same_slot) ||
        (response_had_open && error_slot[i_response_slot]);
  end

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
