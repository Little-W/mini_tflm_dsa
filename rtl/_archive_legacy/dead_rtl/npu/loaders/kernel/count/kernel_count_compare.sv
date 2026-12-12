// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 无符号比较两个定宽计数值。
module kernel_count_compare #(
    parameter int p_width = 48,
    parameter int p_chunk_width = 8
) (
    input  wire logic [p_width-1:0] i_lhs /* 参与无符号大小比较的当前计数 */,
    input  wire logic [p_width-1:0] i_rhs /* 参与无符号大小比较的目标计数 */,
    output logic o_ge /* 当前计数大于或等于目标计数 */
);
    assign o_ge = (i_lhs >= i_rhs);
endmodule

`default_nettype wire
