// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 检查核列与有符号短步长的模加结果是否等于卷积核末列。
module conv_kernel_step_equal (
  input wire logic [15:0] i_base,
  input wire logic signed [2:0] i_step,
  input wire logic [15:0] i_last,
  output logic o_equal
);
  assign o_equal = (i_base + 16'($signed(i_step))) == i_last;
endmodule

`default_nettype wire
