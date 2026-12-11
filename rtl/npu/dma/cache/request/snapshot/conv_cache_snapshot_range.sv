// SPDX-License-Identifier: Apache-2.0
`default_nettype none
module conv_cache_snapshot_range (
  input wire logic [31:0] i_address, i_bound,
  output logic o_below
);
  assign o_below = (i_address < i_bound);
endmodule
`default_nettype wire
