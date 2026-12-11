// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 比较两个定宽候选字段向量是否相等。
module kernel_candidate_equal #(
    parameter int p_width = 160
) (
    input  wire logic [p_width-1:0] i_current /* 当前候选字段向量 */,
    input  wire logic [p_width-1:0] i_saved /* 已保存候选字段向量 */,
    output logic o_equal /* 两组候选字段完全相等 */
);
    assign o_equal = (i_current == i_saved);
endmodule

`default_nettype wire
