// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 比较两个定宽操作数是否完全相等。
module parallel_equal #(
    parameter int unsigned p_width = 32
) (
    input  wire logic [p_width-1:0] i_a, // 第一个定宽操作数
    input  wire logic [p_width-1:0] i_b, // 第二个定宽操作数
    output wire logic o_equal // 所有对应位均相等
);
    assign o_equal = (i_a == i_b);
endmodule

`default_nettype wire
