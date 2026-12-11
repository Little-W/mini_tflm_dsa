// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 检查有符号图像坐标是否非负且严格小于十六位图像尺寸。
module vector_coordinate_bound (
  input  wire logic signed [33:0] i_coordinate, // 待检查的有符号图像坐标。
  input  wire logic [15:0] i_limit, // 该坐标方向的图像尺寸。
  output logic o_in_bounds // 坐标非负且严格小于图像尺寸。
);
  assign o_in_bounds = (i_coordinate[33:16] == 18'd0) && (i_coordinate[15:0] < i_limit);
endmodule

`default_nettype wire
