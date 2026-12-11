// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 计算遍历列位置递增及分组、重复计数器的末端检测。
module kernel_traversal_count #(
    parameter int unsigned p_width = 29
) (
    input wire logic [p_width-1:0] i_column, // 当前列位置
    output logic [p_width-1:0] o_column_next, // 下一列位置
    input wire logic [p_width-1:0] i_group, // 当前列组索引
    input wire logic [p_width-1:0] i_group_limit, // 列组总数
    output logic o_group_last, // 当前是否为最后一个列组
    input wire logic [p_width-1:0] i_repeat, // 当前重复索引
    input wire logic [p_width-1:0] i_repeat_limit, // 重复总次数
    output logic o_repeat_last // 当前是否为最后一次重复
);
    assign o_column_next = i_column + p_width'(1);
    assign o_group_last  = (i_group >= i_group_limit) || ((i_group + p_width'(1)) == i_group_limit);
    assign o_repeat_last = (i_repeat >= i_repeat_limit) || ((i_repeat + p_width'(1)) == i_repeat_limit);
endmodule

`default_nettype wire
