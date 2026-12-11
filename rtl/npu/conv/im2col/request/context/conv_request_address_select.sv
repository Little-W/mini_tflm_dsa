// SPDX-License-Identifier: Apache-2.0
`default_nettype none
module conv_request_address_select #(
  parameter int unsigned p_width = 32
) (
  input wire logic [4:0] i_select,
  input wire logic [4:0][p_width-1:0] i_data,
  output logic [p_width-1:0] o_data
);
  always_comb begin
    o_data = '0;
    for (int i = 0; i < 5; i++) begin
      if (i_select[i]) o_data |= i_data[i];
    end
  end
endmodule
`default_nettype wire
