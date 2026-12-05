// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 十六位长度的模坐标区间最多经过两个高位分段，端点各自完成范围比较。
(* keep_hierarchy = "yes" *)
module conv_coordinate_range #(
  parameter int p_width = 35
) (
  input wire logic [p_width-1:0] i_base, // 待检查的模坐标。
  input wire logic [p_width-1:0] i_lower, // 有效坐标区间的包含下界。
  input wire logic [p_width-1:0] i_upper, // 有效坐标区间的不包含上界。
  input wire logic i_block_cross, // 区间两端位于不同的高位分段。
  output logic o_valid // 待检查坐标位于有效区间。
);
  // 区间跨越高位分段时分别检查两个端点，否则同时检查同一分段的上下界。
  assign o_valid = i_block_cross ?
      (((i_base[p_width-1:16] == i_lower[p_width-1:16]) && !(i_base[15:0] < i_lower[15:0])) ||
       ((i_base[p_width-1:16] == i_upper[p_width-1:16]) && (i_base[15:0] < i_upper[15:0]))) :
      ((i_base[p_width-1:16] == i_lower[p_width-1:16]) &&
       !(i_base[15:0] < i_lower[15:0]) && (i_base[15:0] < i_upper[15:0]));
endmodule

`default_nettype wire
