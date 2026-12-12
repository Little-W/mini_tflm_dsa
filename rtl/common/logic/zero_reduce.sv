// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 并行归并一组数据的各位，全部为零时输出有效。
module zero_reduce #(
    parameter int unsigned p_width = 6,
    parameter int unsigned p_group_width = 0 // 保留接口兼容参数
) (
    input  wire logic [p_width-1:0] i_value, // 需要检查的分组数据
    output wire logic o_zero // 本组全部位均为零
);
    assign o_zero = !(|i_value);
endmodule

`default_nettype wire
