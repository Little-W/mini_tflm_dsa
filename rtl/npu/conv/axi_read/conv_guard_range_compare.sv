// SPDX-License-Identifier: Apache-2.0
`default_nettype none
module conv_guard_range_compare #(
    parameter int unsigned p_width = 33,
    parameter bit p_preserve_equal_output = 1'b1
) (
    input wire logic [p_width-1:0] i_a,
    input wire logic [p_width-1:0] i_b,
    output logic o_less,
    output logic o_equal
);
    assign o_less  = (i_a < i_b);
    assign o_equal = (i_a == i_b);
endmodule
`default_nettype wire
