// SPDX-License-Identifier: Apache-2.0
`default_nettype none
module conv_descriptor_window_target (
  input wire logic i_clk,
  input wire logic i_write,
  input wire logic [31:0] i_preparing_reduction,
  input wire logic [31:0] i_saved_reduction,
  input wire logic [32:0] i_step,
  input wire logic [31:0] i_target,
  output logic o_equal
);
  logic [32:0] target_sum, target_q;
  logic unused_saved_reduction;
  assign unused_saved_reduction = ^i_saved_reduction;
  assign target_sum = {1'b0, i_preparing_reduction} + i_step;
  always_ff @(posedge i_clk) begin
    if (i_write) target_q <= target_sum;
  end
  assign o_equal = (target_q == {1'b0, i_target});
endmodule
`default_nettype wire
