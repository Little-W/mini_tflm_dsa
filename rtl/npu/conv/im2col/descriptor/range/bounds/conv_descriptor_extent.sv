// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 描述符归约起点和空间终点的完整范围检查。
module conv_descriptor_extent #(
  parameter int unsigned p_rw = 5,
  localparam int p_row_low_w = p_rw < 32 ? p_rw : 31,
  localparam int p_row_high_w = 32 - p_row_low_w
) (
  input  wire logic [31:0] i_tile_p0,
  input  wire logic [31:0] i_tile_q0,
  input  wire logic [p_rw-1:0] i_tile_rows,
  input  wire logic [31:0] i_reduction_len,
  input  wire logic [31:0] i_position_count,
  input  wire logic [p_row_high_w-1:0] i_position_high_minus_one_q,
  output logic o_tile_rows_in_range,
  output logic o_tile_q_before_end
);
  logic unused_pos_high_m1;
  assign unused_pos_high_m1 = ^i_position_high_minus_one_q;
  assign o_tile_q_before_end = i_tile_q0 < i_reduction_len;
  assign o_tile_rows_in_range = ({1'b0, i_tile_p0} + {1'b0, 32'(i_tile_rows)}) <= {1'b0, i_position_count};
endmodule

`default_nettype wire
