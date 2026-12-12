// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 计算定宽计数值加一后的结果。
module kernel_count_increment #(
    parameter int unsigned p_width = 29
) (
    input wire logic [p_width-1:0] i_value, // 当前计数值
    output logic [p_width-1:0] o_next // 加一后的计数值
);
    assign o_next = i_value + p_width'(1);
endmodule

`default_nettype wire
