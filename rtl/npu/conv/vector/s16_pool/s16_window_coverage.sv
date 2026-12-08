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
  //! 0. Helper
  //! ---------

  logic [p_channels-1:0] expected [p_slots], seen [p_slots];
  logic [p_slots-1:0] open_slot, error_slot;
  logic same_slot, response_had_open, response_owned;
  logic [p_channels-1:0] response_expected, response_seen, speculative_expected;
  logic [p_channels-1:0] beat_mask, speculative_mask, merged_mask;
  logic invalid_element, speculative_invalid, duplicate_element;
  logic response_fault, speculative_fault;
  logic completion_error, speculative_completion_error;
  logic [p_lanes-1:0] lane_invalid;
  logic [p_channels-1:0] lane_mask [p_lanes];

  //! 1. Input Decode
  //! ---------------

  assign same_slot = i_request_fire && i_request_slot == i_response_slot;
  assign response_had_open = open_slot[i_response_slot];

  // 按已有槽位或同周期新请求预先选择响应状态，避免请求接收信号进入
  // 通道位置比较和重复响应检测的长组合路径。
  always_comb begin
    speculative_expected = i_active;
    response_seen = '0;
    response_owned = 1'b0;
    if (response_had_open) begin
      speculative_expected = expected[i_response_slot];
      response_seen = seen[i_response_slot];
      response_owned = 1'b1;
    end else if (same_slot) begin
      response_owned = 1'b1;
    end
    response_expected = response_owned ? speculative_expected : '0;
  end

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
                if (!speculative_expected[channel]) begin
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
    speculative_mask = '0;
    speculative_invalid = |lane_invalid;
    for (int lane = 0; lane < p_lanes; lane++) begin
      speculative_mask = speculative_mask | lane_mask[lane];
    end

    beat_mask = '0;
    invalid_element = |i_mask;
    if (response_owned) begin
      beat_mask = speculative_mask;
      invalid_element = speculative_invalid;
    end else begin
      // Unknown mask bits are invalid, matching the original lane decoder.
      for (int lane = 0; lane < p_lanes; lane++) begin
        case (i_mask[lane])
          1'b0: ;
          default: invalid_element = 1'b1;
        endcase
      end
    end

    merged_mask = response_seen | beat_mask;
    duplicate_element = |(response_seen & beat_mask);
    speculative_fault = speculative_invalid ||
        (|(response_seen & speculative_mask)) || i_response_error ||
        (response_had_open && error_slot[i_response_slot]);

    // Use the precomputed interpretation only when a response belongs to an
    // open slot or to a request accepted in this cycle.
    case ({response_had_open, same_slot})
      2'b00: response_fault = 1'b1;
      2'b01, 2'b10, 2'b11: response_fault = speculative_fault;
      default: response_fault = invalid_element || duplicate_element ||
          i_response_error || (!response_had_open && !same_slot) ||
          (response_had_open && error_slot[i_response_slot]);
    endcase

    // 先并行完成覆盖比较，再按响应归属选择结果，避免请求接收信号串入宽比较路径。
    speculative_completion_error = speculative_fault ||
        ((response_seen | speculative_mask) != speculative_expected) || !(|speculative_expected);
    case ({response_had_open, same_slot})
      2'b00: completion_error = 1'b1;
      2'b01, 2'b10, 2'b11: completion_error = speculative_completion_error;
      default: completion_error = response_fault ||
          (merged_mask != response_expected) || !(|response_expected);
    endcase
  end

  //! 2. Register Update
  //! ------------------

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
          o_done_error <= completion_error;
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
