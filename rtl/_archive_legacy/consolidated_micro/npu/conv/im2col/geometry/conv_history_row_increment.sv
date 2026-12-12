// SPDX-License-Identifier: Apache-2.0
`default_nettype none
module conv_history_row_increment (
  input wire logic [15:0] i_row,
  output logic [16:0] o_row,
  output logic o_carry
);
  assign o_row   = {1'b0, i_row} + 17'd1;
  assign o_carry = 1'b0;
endmodule
`default_nettype wire
