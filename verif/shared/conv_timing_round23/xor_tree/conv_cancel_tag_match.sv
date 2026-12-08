`default_nettype none
module conv_cancel_tag_match #(
  parameter int unsigned p_width=32
) (
  input wire logic [p_width-1:0] i_a,
  input wire logic [p_width-1:0] i_b,
  output logic o_equal
);
  assign o_equal = ~|(i_a ^ i_b);
endmodule
`default_nettype wire
