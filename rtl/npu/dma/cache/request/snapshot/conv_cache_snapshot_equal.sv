// SPDX-License-Identifier: Apache-2.0
`default_nettype none
module conv_cache_snapshot_equal #(
  parameter int p_width = 30
) (
  input wire logic [p_width-1:0] i_a,
  input wire logic [p_width-1:0] i_b,
  output logic o_equal
);
  assign o_equal = (i_a == i_b);
endmodule
`default_nettype wire
