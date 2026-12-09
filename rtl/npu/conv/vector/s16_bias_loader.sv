// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none
// 将三十二位或六十四位 DMA 数据组装为每通道完整的六十四位有符号偏置。
// o_ready 由本地寄存器直接驱动，消除 16 通道低/高位掩码规约的 5 级 LUT 组合路径。
module s16_bias_loader #(
  parameter int p_channels=16,
  parameter int p_bus_width=64,
  parameter int p_count_width=$clog2(p_channels+1)
) (
  input wire logic clk, rst_n, i_flush, i_start, i_bias_present,
  input wire logic [p_count_width-1:0] i_active,
  input wire logic i_valid,
  input wire logic [31:0] i_byte_offset,
  input wire logic [p_bus_width-1:0] i_data,
  input wire logic i_error,
  output logic o_ready, o_fault,
  output logic signed [63:0] o_bias[p_channels]
);
  logic armed, present, ready_q;
  logic [p_count_width-1:0] active;
  logic [p_channels-1:0] low_seen, high_seen;
  logic [p_channels-1:0] low_seen_next, high_seen_next;
  logic all_seen_next, offset_ok;
  logic [31:0] channel_index;
  assign channel_index = i_byte_offset >> 3;
  assign offset_ok = ((i_byte_offset & 32'(p_bus_width/8-1)) == 0) && channel_index < 32'(active);
  always_comb begin
    low_seen_next = low_seen;
    high_seen_next = high_seen;
    for (int n=0;n<p_channels;n++) begin
      if (channel_index == 32'(n)) begin
        if (p_bus_width == 64) begin
          low_seen_next[n] = 1'b1;
          high_seen_next[n] = 1'b1;
        end else if (i_byte_offset[2]) begin
          high_seen_next[n] = 1'b1;
        end else begin
          low_seen_next[n] = 1'b1;
        end
      end
    end
    all_seen_next = 1'b1;
    for (int n=0;n<p_channels;n++) begin
      if (n < int'(active) && !(low_seen_next[n] && high_seen_next[n])) all_seen_next = 1'b0;
    end
  end
  assign o_ready = ready_q;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      armed <= 0;present <= 0;active <= 0;low_seen <= '0;high_seen <= '0;o_fault <= 0;ready_q <= 1'b0;
      for (int n=0;n<p_channels;n++) o_bias[n] <= 0;
    end else if (i_flush) begin
      armed <= 0;present <= 0;active <= 0;low_seen <= '0;high_seen <= '0;o_fault <= 0;ready_q <= 1'b0;
    end else if (i_start) begin
      armed <= 1;present <= i_bias_present;active <= i_active;
      low_seen <= '0;high_seen <= '0;o_fault <= (i_active > p_count_width'(p_channels));
      ready_q <= !(i_active > p_count_width'(p_channels)) && (!i_bias_present || (i_active == '0));
      for (int n=0;n<p_channels;n++) o_bias[n] <= 0;
    end else if (armed && i_error) begin
      o_fault <= 1;ready_q <= 1'b0;
    end else if (armed && present && i_valid && !o_fault) begin
      if (!offset_ok) begin
        o_fault <= 1;ready_q <= 1'b0;
      end else begin
        low_seen <= low_seen_next;
        high_seen <= high_seen_next;
        ready_q <= all_seen_next;
        for (int n=0;n<p_channels;n++) begin
          if (channel_index == 32'(n)) begin
            if (p_bus_width == 64) begin
              o_bias[n] <= 64'(i_data);
            end else if (i_byte_offset[2]) begin
              o_bias[n][63:32] <= 32'(i_data);
            end else begin
              o_bias[n][31:0] <= 32'(i_data);
            end
          end
        end
      end
    end
  end
endmodule
`default_nettype wire
