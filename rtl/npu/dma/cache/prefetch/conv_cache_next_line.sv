// SPDX-License-Identifier: Apache-2.0
`default_nettype none
module conv_cache_next_line #(
  parameter int p_line_shift = 7
) (
  input wire logic [31:0] i_address,
  output logic [31:0] o_address,
  output logic o_carry
);
  if (p_line_shift > 0) begin : g_byte_offset
    assign o_address[p_line_shift-1:0] = i_address[p_line_shift-1:0];
  end
  assign {o_carry, o_address[31:p_line_shift]} =
    {1'b0, i_address[31:p_line_shift]} + (33 - p_line_shift)'(1);
endmodule
`default_nettype wire
