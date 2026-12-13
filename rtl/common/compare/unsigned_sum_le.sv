// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 判断两个无符号操作数的完整和值是否不超过上限；保留原参数接口，内部使用原生算术比较。
module unsigned_sum_le #(
    parameter int unsigned p_width = 16,
    parameter int unsigned p_group_width = 3 // 保留接口兼容参数
) (
    input  wire logic [p_width-1:0] i_a, // 第一个非负加数
    input  wire logic [p_width-1:0] i_b, // 第二个非负加数
    input  wire logic [p_width-1:0] i_limit, // 和值允许达到的最大值
    output wire logic               o_within // 完整和值不超过上限时为一
);
    assign o_within = ({1'b0, i_a} + {1'b0, i_b}) <= {1'b0, i_limit};
endmodule

`default_nettype wire
