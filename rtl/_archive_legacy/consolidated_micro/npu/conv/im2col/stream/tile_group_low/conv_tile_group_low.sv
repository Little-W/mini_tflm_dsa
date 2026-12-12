// SPDX-License-Identifier: Apache-2.0
`default_nettype none
module conv_tile_group_low #(
  parameter int unsigned p_width = 5,
  parameter int unsigned p_size = 16
) (
  input  wire logic [p_width-1:0] i_group,
  input  wire logic [p_width-1:0] i_first,
  input  wire logic [p_width-1:0] i_columns,
  output logic               o_borrow,
  output logic               o_less,
  output logic               o_default_allows
);
  logic [p_width-1:0] remaining_low;
  assign remaining_low    = i_group - i_first;
  assign o_borrow         = (i_group < i_first);
  assign o_less           = (remaining_low < i_columns);
  assign o_default_allows = (|i_columns) || (p_width'(p_size) <= remaining_low);
endmodule
`default_nettype wire
