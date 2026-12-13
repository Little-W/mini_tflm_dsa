// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 比较两个无符号操作数的大小与相等关系；保留原参数接口，内部使用原生比较表达式。
module unsigned_compare #(
    parameter int unsigned p_width = 32,
    parameter bit p_split_compare = 1'b1 // 保留接口兼容参数
) (
    input  wire logic [p_width-1:0] i_a, // 第一输入操作数
    input  wire logic [p_width-1:0] i_b, // 第二输入操作数
    output wire                     o_less, // 第一无符号操作数小于第二操作数
    output wire                     o_equal // 两个输入操作数相等
);
    assign o_less  = (i_a < i_b);
    assign o_equal = (i_a == i_b);
endmodule

`default_nettype wire
