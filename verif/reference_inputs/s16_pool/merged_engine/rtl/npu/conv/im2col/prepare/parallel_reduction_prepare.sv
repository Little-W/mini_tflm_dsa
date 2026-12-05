// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 为候选分块并行准备通道和卷积核坐标，结果随候选标识失效。
module parallel_reduction_prepare #(
  parameter int p_key_width = 128
) (
  input wire logic i_clk, // 工作时钟
  input wire logic i_rst_n, // 低有效异步复位
  input wire logic i_clear, // 配置变化或错误时清除准备结果
  input wire logic i_candidate_valid, // 当前候选描述符有效
  input wire logic [p_key_width-1:0] i_candidate_key, // 包含位置、通道、行列、组和槽的候选标识
  input wire logic [31:0] i_reduction, // 分块第一个通道位置
  input wire logic [15:0] i_group_channels, // 当前通道组的通道数量
  input wire logic [15:0] i_kernel_width, // 当前卷积核的列数
  output logic o_ready, // 当前候选的坐标准备完成
  output logic [31:0] o_kernel_y, // 卷积核行坐标
  output logic [15:0] o_kernel_x, // 卷积核列坐标
  output logic [31:0] o_tap, // 卷积核位置的线性序号
  output logic [15:0] o_channel, // 通道组内的通道位置
  output logic o_busy // 位置计算正在进行
);
  logic tag_valid, kernel_phase, divider_ready, divider_busy, same_candidate, next_phase;
  logic [p_key_width-1:0] key_q;
  logic [31:0] tap_q, divider_quotient;
  logic [15:0] channel_q, divider_remainder;

  assign same_candidate = tag_valid && i_candidate_valid && i_candidate_key == key_q;
  assign next_phase = same_candidate && !kernel_phase && divider_ready;
  // 先计算通道余数，再复用同一个除法器计算卷积核行列。
  parallel_position_prepare #(.p_key_width(p_key_width)) u_divider (
    .i_clk(i_clk), .i_rst_n(i_rst_n), .i_clear(i_clear || !same_candidate || next_phase),
    .i_candidate_valid(same_candidate), .i_candidate_key(i_candidate_key),
    .i_position(kernel_phase ? tap_q : i_reduction),
    .i_output_width(kernel_phase ? i_kernel_width : i_group_channels),
    .o_ready(divider_ready), .o_output_y(divider_quotient), .o_output_x(divider_remainder),
    .o_busy(divider_busy)
  );
  assign o_ready = same_candidate && kernel_phase && divider_ready;
  assign o_kernel_y = divider_quotient;
  assign o_kernel_x = divider_remainder;
  assign o_tap = tap_q;
  assign o_channel = channel_q;
  assign o_busy = divider_busy;
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) begin
      tag_valid <= 1'b0; kernel_phase <= 1'b0; key_q <= '0;
      tap_q <= '0; channel_q <= '0;
    end else if (i_clear || !i_candidate_valid) begin
      tag_valid <= 1'b0; kernel_phase <= 1'b0;
    end else if (!same_candidate) begin
      tag_valid <= 1'b1; kernel_phase <= 1'b0; key_q <= i_candidate_key;
    end else if (next_phase) begin
      tap_q <= divider_quotient; channel_q <= divider_remainder; kernel_phase <= 1'b1;
    end
  end
endmodule

`default_nettype wire
