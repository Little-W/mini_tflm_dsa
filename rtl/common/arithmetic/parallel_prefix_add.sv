// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 计算定宽加法的和值与最高进位；保留原参数接口，内部使用原生算术表达式以映射到进位链。
module parallel_prefix_add #(
    parameter int unsigned p_width = 32,
    parameter int unsigned p_group_width = 8,
    parameter bit p_preserve_groups = 1'b0,
    parameter int unsigned p_carry_select_width = 0,
    parameter int unsigned p_dsp_split_width = 0,
    parameter bit p_parallel_high_prefix = 1'b0,
    parameter bit p_keep_carry = 1'b1, // 保留接口兼容参数
    parameter bit p_preserve_grouped_unknowns = 1'b0, // 保留接口兼容参数
    parameter bit p_direct_subtract = 1'b0 // 保留接口兼容参数
) (
    input  wire logic [p_width-1:0] i_a, // 第一个定宽操作数
    input  wire logic [p_width-1:0] i_b, // 第二个定宽操作数
    input  wire logic               i_carry, // 低位段传入的进位
    output wire [p_width-1:0]       o_sum, // 本级加法结果
    output wire                     o_carry // 最高位输出进位
);
    assign {o_carry, o_sum} = {1'b0, i_a} + {1'b0, i_b} + {{p_width{1'b0}}, i_carry};
endmodule

`default_nettype wire
