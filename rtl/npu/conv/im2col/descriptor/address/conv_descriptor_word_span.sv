// SPDX-License-Identifier: Apache-2.0
`default_nettype none
module conv_descriptor_word_span #(
  parameter int p_word_shift = 3
) (
  input wire logic [p_word_shift-1:0] i_offset,
  input wire logic [31:0] i_bytes,
  output logic o_inside
);
  localparam int p_word_bytes = 1 << p_word_shift;
  logic [31:0] span_sum;
  assign span_sum = 32'(i_offset) + i_bytes;
  assign o_inside = (span_sum <= 32'(p_word_bytes));
endmodule
`default_nettype wire
