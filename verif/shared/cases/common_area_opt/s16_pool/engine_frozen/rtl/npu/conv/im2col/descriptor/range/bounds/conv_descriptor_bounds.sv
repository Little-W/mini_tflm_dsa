// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 检查描述符空间、归约和通道组范围。
module conv_descriptor_bounds #(
  parameter int p_rw = 5,
  parameter int p_tile_count_w = 5,
  parameter bit p_register_descriptor = 1'b1,
  localparam int p_row_low_w = p_rw < 32 ? p_rw : 31,
  localparam int p_row_high_w = 32 - p_row_low_w
) (
  input wire logic [31:0] i_tile_p0,
  input wire logic [31:0] i_tile_q0,
  input wire logic [p_rw-1:0] i_tile_rows,
  input wire logic [31:0] i_reduction_len,
  input wire logic [31:0] i_position_count,
  input wire logic [p_row_high_w-1:0] i_position_high_minus_one_q,
  input wire logic [15:0] i_channel,
  input wire logic [31:0] i_channel_extended,
  input wire logic [15:0] i_group,
  input wire logic [p_tile_count_w-1:0] i_columns,
  input wire logic [2:0] i_high_relation,
  output logic o_tile_rows_in_range,
  output logic o_tile_q_before_end,
  output logic o_group_fits
);
  conv_descriptor_extent #(.p_rw(p_rw)) u_extent (
    .i_tile_p0(i_tile_p0), .i_tile_q0(i_tile_q0), .i_tile_rows(i_tile_rows),
    .i_reduction_len(i_reduction_len), .i_position_count(i_position_count),
    .i_position_high_minus_one_q(i_position_high_minus_one_q),
    .o_tile_rows_in_range(o_tile_rows_in_range), .o_tile_q_before_end(o_tile_q_before_end)
  );
  if (p_tile_count_w < 16) begin : g_incoming_group_range
    conv_descriptor_group_fits #(
      .p_low_width(p_tile_count_w), .p_saved_high(p_register_descriptor && p_rw <= p_tile_count_w)
    ) u_fits (
      .i_channel(i_channel), .i_group(i_group), .i_columns(i_columns),
      .i_high_relation(i_high_relation), .o_fits(o_group_fits)
    );
  end else begin : g_incoming_group_range_wide
    assign o_group_fits = 32'(i_columns) <= 32'(i_group) - i_channel_extended;
  end
endmodule
`default_nettype wire
