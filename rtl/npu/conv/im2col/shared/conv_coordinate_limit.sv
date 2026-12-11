// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 检查坐标高位为零且低十六位小于上界。
module conv_coordinate_limit #(
  parameter int unsigned p_width = 35
) (
  input wire logic [p_width-1:0] i_coordinate,
  input wire logic [15:0] i_limit,
  output logic o_valid
);
  assign o_valid = !(|i_coordinate[p_width-1:16]) && (i_coordinate[15:0] < i_limit);
endmodule

`default_nettype wire
