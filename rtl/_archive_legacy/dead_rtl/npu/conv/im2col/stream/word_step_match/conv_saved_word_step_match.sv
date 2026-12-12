// SPDX-License-Identifier: Apache-2.0
`default_nettype none
module conv_saved_word_step_match #(
  parameter int unsigned p_width = 29,
  parameter int unsigned p_step = 0
) (
  input wire logic [p_width-1:0] i_a,
  input wire logic [p_width-1:0] i_saved,
  input wire logic i_forward,
  output logic o_equal
);
  logic saved_equal;
  assign saved_equal = ((i_a + p_width'(p_step)) == i_saved);
  assign o_equal     = i_forward ? (p_width'(p_step) == '0) : saved_equal;
endmodule
`default_nettype wire
