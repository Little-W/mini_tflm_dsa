// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// =============================================================================
// 模块名：conv_geometry_movement_add
// 功能描述：
//   计算卷积几何坐标/地址推进时的完整 32 位模加法结果，采用纯行为级加法表达式
//   以直接利用目标器件的快速进位链并减少 LUT 占用。
// =============================================================================
module conv_geometry_movement_add (
  input  wire logic [31:0] i_base,  // 计算起始位置
  input  wire logic [31:0] i_delta, // 本次有符号编码位移
  output logic [31:0] o_sum    // 本级 32 位模加法结果
);

  logic unused_carry;
  assign {unused_carry, o_sum} = {1'b0, i_base} + {1'b0, i_delta};

endmodule

`default_nettype wire
