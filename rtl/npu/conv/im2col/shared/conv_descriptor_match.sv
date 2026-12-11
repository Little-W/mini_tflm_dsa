// SPDX-License-Identifier: Apache-2.0
`default_nettype none
module conv_descriptor_match #(
  parameter int unsigned p_width = 32,
  parameter bit p_preserve_groups = 1'b0,
  parameter int unsigned p_reduce_group_width = 0,
  parameter bit p_preserve_result = 1'b1
) (
  input wire logic [p_width-1:0] i_a,
  input wire logic [p_width-1:0] i_b,
  output logic o_equal
);
  assign o_equal = (i_a == i_b);
endmodule
`default_nettype wire
