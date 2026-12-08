// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// =============================================================================
// 模块名：conv_coordinate_range
// 功能描述：
//   检查模坐标 i_base 是否落在预计算的半开区间 [i_lower, i_upper) 内。由于区间
//   长度严格小于 2^16，最多跨越两个高 19 位分段，因此将高位相等比较与低 16 位
//   无符号比较分离以缩短组合路径。
// 优化说明：
//   移除 keep_hierarchy 约束，允许综合器在相邻坐标边界检查间共享公共比较逻辑。
// =============================================================================
module conv_coordinate_range #(
  parameter int p_width = 35 // 模坐标位宽
) (
  input  wire logic [p_width-1:0] i_base,        // 待检查的模坐标
  input  wire logic [p_width-1:0] i_lower,       // 有效坐标区间的包含下界
  input  wire logic [p_width-1:0] i_upper,       // 有效坐标区间的不包含上界
  input  wire logic               i_block_cross, // 区间两端是否位于不同的高位分段
  output logic                    o_valid        // 待检查坐标位于有效区间内
);

  // 区间跨越高位分段时分别检查两个端点，否则同时检查同一分段的上下界。
  assign o_valid = i_block_cross ?
      (((i_base[p_width-1:16] == i_lower[p_width-1:16]) && !(i_base[15:0] < i_lower[15:0])) ||
       ((i_base[p_width-1:16] == i_upper[p_width-1:16]) && (i_base[15:0] < i_upper[15:0]))) :
      ((i_base[p_width-1:16] == i_lower[p_width-1:16]) &&
       !(i_base[15:0] < i_lower[15:0]) && (i_base[15:0] < i_upper[15:0]));

endmodule

`default_nettype wire
