// SPDX-License-Identifier: Apache-2.0
`default_nettype none
module conv_word_step_match #(
  parameter int unsigned p_width = 29,
  parameter int unsigned p_step = 0
) (
  input wire logic [p_width-1:0] i_a,
  input wire logic [p_width-1:0] i_target,
  output logic o_equal
);
  assign o_equal = ((i_a + p_width'(p_step)) == i_target);
endmodule
`default_nettype wire
