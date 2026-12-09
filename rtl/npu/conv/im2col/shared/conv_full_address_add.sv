// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// =============================================================================
// 模块名：conv_full_address_add
// 功能描述：
//   计算 32 位完整地址或索引的模加法结果，采用纯行为级 SystemVerilog 加法表达，
//   在保持二态综合与四态仿真一致性的同时最小化 LUT 开销。
// =============================================================================
module conv_full_address_add (
  input  wire logic [31:0] i_a,   // 起始地址或完整索引
  input  wire logic [31:0] i_b,   // 本次增加的定宽偏移
  output logic [31:0] o_sum  // 三十二位模加法结果
);

  logic unused_carry;
  assign {unused_carry, o_sum} = {1'b0, i_a} + {1'b0, i_b};

endmodule

`default_nettype wire
