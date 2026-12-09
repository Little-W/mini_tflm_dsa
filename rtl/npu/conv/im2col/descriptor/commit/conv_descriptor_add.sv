// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// =============================================================================
// 模块名：conv_descriptor_add
// 功能描述：
//   计算描述符提交阶段的定宽带进位模加法结果，采用纯行为级 SystemVerilog 写法
//   让综合工具直接映射到高效进位链，避免手工分组前缀树带来的多余 LUT 消耗。
// =============================================================================
module conv_descriptor_add #(
  parameter int p_width = 35 // 加法器位宽
) (
  input  wire logic [p_width-1:0] i_a,     // 第一个定宽操作数
  input  wire logic [p_width-1:0] i_b,     // 第二个定宽操作数
  input  wire logic               i_carry, // 最低位输入进位
  output logic [p_width-1:0] o_sum    // 保留完整位宽的模加法结果
);

  logic unused_carry;
  assign {unused_carry, o_sum} = {1'b0, i_a} + {1'b0, i_b} + {{p_width{1'b0}}, i_carry};

endmodule

`default_nettype wire
