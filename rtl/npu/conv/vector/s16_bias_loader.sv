// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none
// 将三十二位或六十四位 DMA 数据组装为每通道完整的六十四位有符号偏置。
module s16_bias_loader #(
  parameter int p_channels=16,
  parameter int p_bus_width=64,
  localparam int p_count_width=$clog2(p_channels+1)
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
  localparam int p_idx_width = (p_channels <= 1) ? 1 : $clog2(p_channels);
  localparam int p_align_bits = $clog2(p_bus_width/8);

  logic armed, present;
  logic [p_count_width-1:0] active;
  logic [p_channels-1:0] low_seen, high_seen;
  logic [p_channels-1:0] seen_both, active_mask;
  logic all_seen, offset_ok, load_fire;
  logic [28:0] channel_index;
  logic [p_idx_width-1:0] ch_idx;
  logic [63:0] shared_wr_data64;
  logic [31:0] shared_wr_data32;

  assign channel_index = i_byte_offset[31:3];
  assign ch_idx = channel_index[p_idx_width-1:0];
  assign offset_ok = (i_byte_offset[p_align_bits-1:0] == '0) &&
                     (channel_index[28:p_count_width] == '0) &&
                     (channel_index[p_count_width-1:0] < active);
  assign load_fire = armed && present && i_valid && !o_fault && offset_ok;

  assign seen_both = (p_bus_width == 64) ? low_seen : (low_seen & high_seen);
  always_comb begin
    active_mask = '0;
    for (int n = 0; n < p_channels; n++) begin
      active_mask[n] = (p_count_width'(n) < active);
    end
    all_seen = ((seen_both & active_mask) == active_mask);
  end
  assign o_ready = armed && !o_fault && (!present || all_seen);

  // Share the clear-vs-data mux once across all p_channels banks so Vivado
  // does not replicate a 2:1 LUT mux in front of every bias FF.
  assign shared_wr_data64 = i_start ? 64'd0 : 64'(i_data);
  assign shared_wr_data32 = i_start ? 32'd0 : 32'(i_data);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      armed <= 1'b0;
      present <= 1'b0;
      active <= '0;
      low_seen <= '0;
      high_seen <= '0;
      o_fault <= 1'b0;
      for (int n = 0; n < p_channels; n++) o_bias[n] <= 64'sd0;
    end else if (i_flush) begin
      armed <= 1'b0;
      present <= 1'b0;
      active <= '0;
      low_seen <= '0;
      high_seen <= '0;
      o_fault <= 1'b0;
    end else begin
      if (i_start) begin
        armed <= 1'b1;
        present <= i_bias_present;
        active <= i_active;
        low_seen <= '0;
        high_seen <= '0;
        o_fault <= (i_active > p_count_width'(p_channels));
      end else if (armed && i_error) begin
        o_fault <= 1'b1;
      end else if (armed && present && i_valid && !o_fault) begin
        if (!offset_ok) begin
          o_fault <= 1'b1;
        end else begin
          if (p_bus_width == 64) begin
            low_seen[ch_idx] <= 1'b1;
          end else if (i_byte_offset[2]) begin
            high_seen[ch_idx] <= 1'b1;
          end else begin
            low_seen[ch_idx] <= 1'b1;
          end
        end
      end

      for (int n = 0; n < p_channels; n++) begin
        if (p_bus_width == 64) begin
          if (i_start || (load_fire && (ch_idx == p_idx_width'(n)))) begin
            o_bias[n] <= shared_wr_data64;
          end
        end else begin
          if (i_start || (load_fire && (ch_idx == p_idx_width'(n)) && !i_byte_offset[2])) begin
            o_bias[n][31:0] <= shared_wr_data32;
          end
          if (i_start || (load_fire && (ch_idx == p_idx_width'(n)) && i_byte_offset[2])) begin
            o_bias[n][63:32] <= shared_wr_data32;
          end
        end
      end
    end
  end
endmodule
`default_nettype wire
