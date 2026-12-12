// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// =============================================================================
// 模块名：conv_descriptor_address_add
// 功能描述：
//   计算描述符提交阶段的完整定宽字节地址和值，采用纯行为级 SystemVerilog 写法，
//   在保持完整模加与四态传播语义的同时消除冗余并行前缀树开销。
// =============================================================================
module conv_descriptor_address_add #(
  parameter int p_width = 32 // 地址加法位宽
) (
  input  wire logic [p_width-1:0] i_a,     // 已保存的地址基值
  input  wire logic [p_width-1:0] i_b,     // 本次提交的地址增量
  input  wire logic               i_carry, // 最低位输入进位
  output logic [p_width-1:0] o_sum    // 提交阶段的完整定宽地址
);

  logic unused_carry;
  assign {unused_carry, o_sum} = {1'b0, i_a} + {1'b0, i_b} + {{p_width{1'b0}}, i_carry};

endmodule

`default_nettype wire
