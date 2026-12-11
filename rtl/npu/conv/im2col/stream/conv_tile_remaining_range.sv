// SPDX-License-Identifier: Apache-2.0
`default_nettype none
module conv_tile_remaining_range #(
  parameter int unsigned p_width = 5,
  parameter int unsigned p_size = 16
) (
  input wire logic [16:0] i_remaining,
  input wire logic [p_width-1:0] i_columns,
  output logic o_fits
);
  logic [p_width-1:0] eff_cols;
  assign eff_cols = (i_columns == '0) ? p_width'(p_size) : i_columns;
  assign o_fits   = !i_remaining[16] && (17'(eff_cols) <= i_remaining);
endmodule
`default_nettype wire
