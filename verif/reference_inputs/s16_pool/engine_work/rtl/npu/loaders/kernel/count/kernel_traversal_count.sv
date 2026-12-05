// SPDX-License-Identifier: Apache-2.0
`default_nettype none

module kernel_traversal_count #(
    parameter int unsigned p_width = 32
) (
    input wire logic [p_width-1:0] i_column,
    input wire logic [p_width-1:0] i_group, i_group_limit,
    input wire logic [p_width-1:0] i_repeat, i_repeat_limit,
    output logic [p_width-1:0] o_column_next,
    output logic o_group_last, o_repeat_last
);
    (* keep_hierarchy = "yes" *) kernel_count_increment #(.p_width(p_width)) u_column_next (
        .i_value(i_column), .o_next(o_column_next)
    );
    kernel_count_next_reaches #(.p_width(p_width)) u_group_limit (
        .i_value(i_group), .i_limit(i_group_limit), .o_reaches(o_group_last)
    );
    kernel_count_next_reaches #(.p_width(p_width)) u_repeat_limit (
        .i_value(i_repeat), .i_limit(i_repeat_limit), .o_reaches(o_repeat_last)
    );
endmodule

`default_nettype wire
