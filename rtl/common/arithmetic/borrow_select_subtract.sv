// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 计算两个无符号操作数的定宽差值与最高借位；保留原参数接口，内部使用原生减法表达式。
module borrow_select_subtract #(
    parameter int unsigned p_width = 5,
    parameter int unsigned p_group_width = 3 // 保留接口兼容参数
) (
    input  wire logic [p_width-1:0] i_a, // 第一输入操作数
    input  wire logic [p_width-1:0] i_b, // 第二输入操作数
    output wire [p_width:0]         o_difference // 第一操作数减去第二操作数的定宽结果
);
    assign o_difference = {1'b0, i_a} - {1'b0, i_b};
endmodule

`default_nettype wire
