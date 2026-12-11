// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 检查分块通道列范围是否满足组内余量条件。
module conv_descriptor_group_fits #(
  parameter int unsigned p_low_width = 5,
  parameter bit p_saved_high = 1'b1,
  localparam int unsigned p_high_width = 16 - p_low_width
) (
  input  wire logic [15:0] i_channel,
  input  wire logic [15:0] i_group,
  input  wire logic [p_low_width-1:0] i_columns,
  input  wire logic [2:0] i_high_relation,
  output logic o_fits
);
  logic unused_inputs;
  assign unused_inputs = ^{p_saved_high, i_high_relation};
  logic [16:0] channel_end;
  assign channel_end = {1'b0, i_channel} + 17'(i_columns);
  assign o_fits = (i_group < i_channel) || (channel_end <= {1'b0, i_group});
endmodule

`default_nettype wire
