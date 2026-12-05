`timescale 1ns/1ps
`default_nettype none
// 将三十二位或六十四位 DMA 数据组装为每通道完整的六十四位有符号偏置。
module s16_bias_loader #(
  parameter int p_channels=16,
  parameter int p_bus_width=64,
  parameter int p_count_width=$clog2(p_channels+1)
) (
  input wire logic clk, // 工作时钟。
  input wire logic rst_n, // 低有效复位，取消当前加载。
  input wire logic i_flush, // 取消当前任务并清除加载状态。
  input wire logic i_start, // 开始装载一组通道的偏置。
  input wire logic i_bias_present, // 当前配置提供偏置；为零时使用全零偏置。
  input wire logic [p_count_width-1:0] i_active, // 本组有效通道数量。
  input wire logic i_valid, // 当前 DMA 原始数据拍有效。
  input wire logic [31:0] i_byte_offset, // 当前数据拍相对偏置组起点的字节偏移。
  input wire logic [p_bus_width-1:0] i_data, // 小端字节序的 DMA 原始数据。
  input wire logic i_error, // 当前 DMA 事务报告错误。
  output logic o_ready, // 所有有效通道的完整偏置已准备好。
  output logic o_fault, // 接收到无效偏移或 DMA 错误。
  output logic signed [63:0] o_bias[p_channels] // 各通道组装完成的完整偏置。
);
  logic armed, present;
  logic [p_count_width-1:0] active;
  logic [p_channels-1:0] low_seen, high_seen;
  logic all_seen, offset_ok;
  logic [31:0] channel_index;
  assign channel_index = i_byte_offset >> 3;
  assign offset_ok = ((i_byte_offset & 32'(p_bus_width/8-1)) == 0) &&
      channel_index < 32'(active);
  always_comb begin
    all_seen=1'b1;
    for (int n=0;n<p_channels;n++) begin
      if (n < int'(active) && !(low_seen[n] && high_seen[n])) all_seen=1'b0;
    end
  end
  assign o_ready = armed && !o_fault && (!present || all_seen);
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      armed <= 0;present <= 0;active <= 0;low_seen <= '0;high_seen <= '0;o_fault <= 0;
      for (int n=0;n<p_channels;n++) o_bias[n] <= 0;
    end else if (i_flush) begin
      armed <= 0;present <= 0;active <= 0;low_seen <= '0;high_seen <= '0;o_fault <= 0;
    end else if (i_start) begin
      armed <= 1;present <= i_bias_present;active <= i_active;
      low_seen <= '0;high_seen <= '0;o_fault <= (i_active > p_count_width'(p_channels));
      for (int n=0;n<p_channels;n++) o_bias[n] <= 0;
    end else if (armed && i_error) begin
      o_fault <= 1;
    end else if (armed && present && i_valid && !o_fault) begin
      if (!offset_ok) o_fault <= 1;
      else begin
        for (int n=0;n<p_channels;n++) begin
          if (channel_index == 32'(n)) begin
            if (p_bus_width == 64) begin
              o_bias[n] <= 64'(i_data);
              low_seen[n] <= 1;high_seen[n] <= 1;
            end else if (i_byte_offset[2]) begin
              o_bias[n][63:32] <= 32'(i_data);
              high_seen[n] <= 1;
            end else begin
              o_bias[n][31:0] <= 32'(i_data);
              low_seen[n] <= 1;
            end
          end
        end
      end
    end
  end
endmodule
`default_nettype wire
