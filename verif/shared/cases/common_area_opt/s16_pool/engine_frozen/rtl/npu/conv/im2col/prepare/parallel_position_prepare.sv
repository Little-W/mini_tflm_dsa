// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 在候选分块等待期间计算输出空间位置，结果与完整候选标识及配置绑定。
module parallel_position_prepare #(
  parameter int p_key_width = 128
) (
  input wire logic i_clk, // 工作时钟
  input wire logic i_rst_n, // 低有效异步复位
  input wire logic i_clear, // 配置变化或错误时清除准备结果
  input wire logic i_candidate_valid, // 当前候选描述符有效
  input wire logic [p_key_width-1:0] i_candidate_key, // 包含位置、通道、行列、组和槽的候选标识
  input wire logic [31:0] i_position, // 分块第一个输出位置
  input wire logic [15:0] i_output_width, // 当前配置的输出宽度
  output logic o_ready, // 当前候选的结果已经准备完成
  output logic [31:0] o_output_y, // 输出行坐标
  output logic [15:0] o_output_x, // 输出列坐标
  output logic o_busy // 正在计算候选位置
);
  logic [p_key_width-1:0] key_q;
  logic [15:0] remainder_q;
  logic [31:0] dividend_q;
  logic [5:0] count_q;
  logic valid_q, busy_q, same_candidate;
  logic [16:0] trial, difference;
  logic [31:0] next_dividend;
  logic [15:0] next_remainder;

  assign same_candidate = i_candidate_valid && i_candidate_key == key_q;
  assign trial = {remainder_q, dividend_q[31]};
  assign difference = trial - {1'b0, i_output_width};
  assign next_dividend = {dividend_q[30:0], !difference[16]};
  assign next_remainder = difference[16] ? trial[15:0] : difference[15:0];
  assign o_ready = valid_q && same_candidate;
  assign o_output_y = dividend_q;
  assign o_output_x = remainder_q;
  assign o_busy = busy_q;

  // 候选发生变化时重新保存身份并开始计算；失效结果不会被使用。
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) begin
      valid_q <= 1'b0;
      busy_q <= 1'b0;
      count_q <= '0;
      key_q <= '0;
      remainder_q <= '0;
      dividend_q <= '0;
    end else if (i_clear || !i_candidate_valid) begin
      valid_q <= 1'b0;
      busy_q <= 1'b0;
    end else if (!same_candidate || (!busy_q && !valid_q)) begin
      key_q <= i_candidate_key;
      remainder_q <= '0;
      dividend_q <= i_position;
      count_q <= '0;
      valid_q <= 1'b0;
      busy_q <= i_output_width != 0;
    end else if (busy_q) begin
      dividend_q <= next_dividend;
      remainder_q <= next_remainder;
      if (count_q == 6'd31) begin
        valid_q <= 1'b1;
        busy_q <= 1'b0;
      end else count_q <= count_q + 1'b1;
    end
  end
endmodule

`default_nettype wire
