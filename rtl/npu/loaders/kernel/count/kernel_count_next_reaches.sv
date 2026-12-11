// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 检查定宽计数值是否已达到或下一步将达到上限。
module kernel_count_next_reaches #(
    parameter int unsigned p_width = 29
) (
    input wire logic [p_width-1:0] i_value, // 当前计数值
    input wire logic [p_width-1:0] i_limit, // 比较上限
    output logic o_reached // 当前值已达上限或加一后等于上限
);
    assign o_reached = (i_value >= i_limit) || ((i_value + p_width'(1)) == i_limit);
endmodule

`default_nettype wire
