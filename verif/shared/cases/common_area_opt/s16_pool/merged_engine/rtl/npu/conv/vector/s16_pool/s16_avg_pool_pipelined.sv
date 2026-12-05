// SPDX-License-Identifier: Apache-2.0
`default_nettype none
// 逐位求商后分阶段舍入和限幅，输出保持到调用方接收。
module s16_avg_pool_pipelined #(
  parameter int unsigned p_max_taps = 256,
  parameter int unsigned p_count_width = $clog2(p_max_taps + 1)
) (
  input wire logic clk, // 工作时钟。
  input wire logic rst_n, // 低有效异步复位，撤销在途请求。
  input wire logic i_enable, // 允许接收输入并推进计算。
  input wire logic i_abort, // 撤销在途请求或待接收输出。
  input wire logic i_valid, // 输入请求有效。
  output logic o_ready, // 当前时钟沿能够接收输入。
  input wire logic signed [31:0] i_sum, // 有符号池化累加和。
  input wire logic [p_count_width-1:0] i_count, // 有效元素数。
  input wire logic signed [15:0] i_activation_min, // 有符号激活下限。
  input wire logic signed [15:0] i_activation_max, // 有符号激活上限。
  output logic o_valid, // 输出结果有效并保持至接收。
  input wire logic i_ready, // 调用方能够接收结果。
  output logic o_busy, // 正在计算或等待结果接收。
  output logic signed [15:0] o_data, // 经过舍入与限幅的结果。
  output logic o_error // 有效元素数为零或超过参数上限。
);
  typedef enum logic [2:0] {IDLE, DIVIDE, DECIDE, SIGN, CLAMP, RESULT} state_t;
  state_t state;
  logic [31:0] quotient;
  logic [p_count_width-1:0] divisor, remainder;
  logic [5:0] bits_left;
  logic negative, increment_q;
  logic signed [15:0] activation_min, activation_max;
  logic [p_count_width:0] trial, difference;
  logic quotient_bit;
  logic [p_count_width-1:0] remainder_next;
  logic [32:0] sign_bits;
  logic signed [32:0] rounded_q, clamped_value;

  assign o_ready = i_enable && !i_abort && state == IDLE;
  assign o_valid = !i_abort && state == RESULT;
  assign o_busy = state != IDLE;

  // 每次取一位被除数，余数比较与减法保持在当前运算周期内。
  assign trial = {remainder, quotient[31]};
  assign quotient_bit = trial >= {1'b0, divisor};
  assign difference = trial - {1'b0, divisor};
  assign remainder_next = quotient_bit ? difference[p_count_width-1:0] : trial[p_count_width-1:0];

  // 商的符号转换和舍入合并为一次定宽加法。
  assign sign_bits = {1'b0, quotient} ^ {33{negative}};
  always_comb begin
    clamped_value = rounded_q;
    if (rounded_q < $signed({{17{activation_min[15]}}, activation_min}))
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
      increment_q <= 1'b0;
      activation_min <= '0;
      activation_max <= '0;
      rounded_q <= '0;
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
          if (bits_left == 6'd1) state <= DECIDE;
        end
        DECIDE: begin
          increment_q <= (remainder > (divisor - remainder)) ||
              ((remainder == (divisor - remainder)) && quotient[0]);
          state <= SIGN;
        end
        SIGN: begin
          rounded_q <= $signed(sign_bits + 33'(negative ^ increment_q));
          state <= CLAMP;
        end
        CLAMP: begin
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
