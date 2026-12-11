// SPDX-License-Identifier: Apache-2.0
`default_nettype none
module conv_request_pixel_select #(
  parameter int p_width = 32
) (
  input wire logic i_descriptor,
  input wire logic i_row,
  input wire logic i_tap,
  input wire logic [9:0] i_incoming_select,
  input wire logic [9:0][p_width-1:0] i_incoming_pixel,
  input wire logic [2:0][p_width-1:0] i_running_pixel,
  output logic [p_width-1:0] o_pixel
);
  logic [p_width-1:0] incoming_val, running_val;
  always_comb begin
    incoming_val = '0;
    for (int i = 0; i < 10; i++) begin
      if (i_incoming_select[i]) incoming_val |= i_incoming_pixel[i];
    end
  end
  assign running_val = i_row ? i_running_pixel[0] : (i_tap ? i_running_pixel[1] : i_running_pixel[2]);
  assign o_pixel     = i_descriptor ? incoming_val : running_val;
endmodule
`default_nettype wire
