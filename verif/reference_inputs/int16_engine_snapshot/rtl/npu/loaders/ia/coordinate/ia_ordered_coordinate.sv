// SPDX-License-Identifier: Apache-2.0
`default_nettype none

module ia_ordered_coordinate #(
    parameter int unsigned p_width = 32,
    parameter int unsigned p_low_width = 4
) (
    input wire logic i_update,
    input wire logic [p_width-1:0] i_p_base, i_q_base,
    input wire logic [p_width-1:0] i_p_next_base, i_q_next_base,
    input wire logic [p_width-1:0] i_p_offset, i_q_offset,
    input wire logic [p_width-p_low_width-1:0] i_p_target,
    output logic o_p_match,
    output logic [1:0] o_update_match
);
    ia_ordered_coordinate_equal #(.p_width(p_width), .p_low_width(p_low_width)) u_p_match (
        .i_a(i_p_offset), .i_b(i_p_base), .i_target(i_p_target), .o_equal(o_p_match)
    );
    ia_ordered_coordinate_update #(.p_width(p_width), .p_low_width(p_low_width)) u_p_update (
        .i_update(i_update), .i_base(i_p_base), .i_next_base(i_p_next_base),
        .i_offset(i_p_offset), .o_equal(o_update_match[0])
    );
    ia_ordered_coordinate_update #(
        .p_width(p_width), .p_low_width(p_low_width), .p_preserve_increment_groups(1'b0)
    ) u_q_update (
        .i_update(i_update), .i_base(i_q_base), .i_next_base(i_q_next_base),
        .i_offset(i_q_offset), .o_equal(o_update_match[1])
    );
endmodule

`default_nettype wire
