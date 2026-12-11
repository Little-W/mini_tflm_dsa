// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 并行计算坐标步进量和低位范围关系，直接映射到原生进位链。
module conv_coordinate_step #(
  parameter int p_width = 35,
  parameter bit p_preserve_range = 1'b1
) (
  input wire logic [p_width-1:0] i_base,
  input wire logic [p_width-1:0] i_delta,
  input wire logic [15:0] i_limit,
  output logic [p_width-1:0] o_sum,
  output logic o_valid
);
  logic unused_preserve_range;
  assign unused_preserve_range = p_preserve_range;
  assign o_sum = i_base + i_delta;
  assign o_valid = !(|o_sum[p_width-1:16]) && (o_sum[15:0] < i_limit);
endmodule

`default_nettype wire
