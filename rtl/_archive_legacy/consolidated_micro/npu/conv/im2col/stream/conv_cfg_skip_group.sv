// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 计算配置归约起点加上两倍通道组宽度，保留完整三十三位地址。
module conv_cfg_skip_group (
  input wire logic [31:0] i_reduction,
  input wire logic [15:0] i_group_channels,
  output logic [32:0] o_result
);
  assign o_result = {1'b0, i_reduction} + {16'd0, i_group_channels, 1'b0};
endmodule

`default_nettype wire
