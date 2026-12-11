// SPDX-License-Identifier: Apache-2.0
`default_nettype none
module conv_descriptor_group_steps (
  input wire logic [31:0] i_reduction,
  input wire logic [15:0] i_group_channels,
  output logic [32:0] o_next_group,
  output logic [32:0] o_skip_group
);
  assign o_next_group = {1'b0, i_reduction} + {17'd0, i_group_channels};
  assign o_skip_group = {1'b0, i_reduction} + {16'd0, i_group_channels, 1'b0};
endmodule
`default_nettype wire
