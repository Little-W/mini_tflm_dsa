// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 定宽条件加一。
module conditional_increment #(
    parameter int unsigned p_width = 28,
    parameter int unsigned p_group_width = 4, // 保留接口兼容参数
    parameter bit p_native_groups = 1'b0 // 保留接口兼容参数
) (
    input  wire logic [p_width-1:0] i_value, // 参与定宽运算的数值
    input  wire logic i_enable, // 条件步进使能
    output wire logic [p_width-1:0] o_result // 按定宽回绕后的运算结果
);
    assign o_result = i_value + p_width'(i_enable);
endmodule

`default_nettype wire
