// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none
// 按有效元素数执行有符号平均池化，并按最近偶数舍入及激活范围限幅。
module s16_avg_pool_divider #(
  parameter int unsigned p_max_taps = 256,
  parameter int unsigned p_count_width = $clog2(p_max_taps + 1)
) (
  input wire logic clk,
  input wire logic rst_n,
  input wire logic i_enable,
  input wire logic i_abort,
  input wire logic i_valid,
  output logic o_ready,
  input wire logic signed [31:0] i_sum,
  input wire logic [p_count_width-1:0] i_count,
  input wire logic signed [15:0] i_activation_min,
  input wire logic signed [15:0] i_activation_max,
  output logic o_valid,
  input wire logic i_ready,
  output logic o_busy,
  output logic signed [15:0] o_data,
  output logic o_error
);
  typedef enum logic [1:0] {IDLE, DIVIDE, ROUND, RESULT} state_t;
  state_t state;
  logic [31:0] quotient;
  logic [p_count_width-1:0] divisor, remainder;
  logic [5:0] bits_left;
  logic negative;
  logic signed [15:0] activation_min, activation_max;
  logic [p_count_width:0] trial, divisor_extended;
  logic [p_count_width:0] difference;
  logic quotient_bit;
  logic [p_count_width-1:0] remainder_next;
  logic round_increment;
  logic signed [32:0] signed_quotient, rounded_value, clamped_value;

  assign o_ready = i_enable && !i_abort && (state == IDLE);
  assign o_valid = (state == RESULT) && !i_abort;
  assign o_busy = (state != IDLE);

  assign trial = {remainder, quotient[31]};
  assign divisor_extended = {1'b0, divisor};
  assign quotient_bit = trial >= divisor_extended;
  assign difference = trial - divisor_extended;
  assign remainder_next = quotient_bit ? difference[p_count_width-1:0] : trial[p_count_width-1:0];

  assign round_increment = (remainder > (divisor - remainder)) ||
      ((remainder == (divisor - remainder)) && quotient[0]);
  assign signed_quotient = negative ? -$signed({1'b0, quotient}) : $signed({1'b0, quotient});
  assign rounded_value = negative ? (signed_quotient - $signed({32'd0, round_increment})) :
                                    (signed_quotient + $signed({32'd0, round_increment}));
  always_comb begin
    clamped_value = rounded_value;
    if (rounded_value < $signed({{17{activation_min[15]}}, activation_min}))
      clamped_value = $signed({{17{activation_min[15]}}, activation_min});
    if (clamped_value > $signed({{17{activation_max[15]}}, activation_max}))
      clamped_value = $signed({{17{activation_max[15]}}, activation_max});
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state <= IDLE;
      quotient <= '0;
      divisor <= '0;
      remainder <= '0;
      bits_left <= '0;
      negative <= 1'b0;
      activation_min <= '0;
      activation_max <= '0;
      o_data <= '0;
      o_error <= 1'b0;
    end else if (i_abort) begin
      state <= IDLE;
      o_error <= 1'b0;
    end else if ((state == RESULT) && i_ready) begin
      state <= IDLE;
    end else if (i_enable) begin
      case (state)
        IDLE: if (i_valid) begin
          if ((i_count == '0) || (i_count > p_count_width'(p_max_taps))) begin
            o_error <= 1'b1;
            o_data <= '0;
            state <= RESULT;
          end else begin
            quotient <= i_sum[31] ? (~$unsigned(i_sum) + 32'd1) : $unsigned(i_sum);
            divisor <= i_count;
            remainder <= '0;
            bits_left <= 6'd32;
            negative <= i_sum[31];
            activation_min <= i_activation_min;
            activation_max <= i_activation_max;
            o_error <= 1'b0;
            state <= DIVIDE;
          end
        end
        DIVIDE: begin
          quotient <= {quotient[30:0], quotient_bit};
          remainder <= remainder_next;
          bits_left <= bits_left - 1'b1;
          if (bits_left == 6'd1) state <= ROUND;
        end
        ROUND: begin
          o_data <= clamped_value[15:0];
          state <= RESULT;
        end
        RESULT: ;
        default: state <= IDLE;
      endcase
    end
  end
endmodule
`default_nettype wire
