// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 比较输出写回的索引与上界，使用原生无符号比较映射至 Xilinx CARRY4 进位链。
module oa_writer_compare #(
    parameter int unsigned p_width = 32
) (
    input  wire logic [p_width-1:0] i_value, // 待检查的索引或字节偏移。
    input  wire logic [p_width-1:0] i_limit, // 当前范围的排他上界。
    output logic                    o_less   // 输入值严格小于上界。
);
    assign o_less = (i_value < i_limit);
endmodule

`default_nettype wire
