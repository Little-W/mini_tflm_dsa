// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 将一拍窗口的有效元素数加入完整接收计数，高位传播条件与低位加法并行计算。
module vector_window_count_add #(
    parameter int unsigned p_width = 32,
    parameter int unsigned p_increment_width = 4
) (
    input wire logic [p_width-1:0] i_value, // 当前已接收元素数，保留完整定宽回绕行为。
    input wire logic [p_increment_width-1:0] i_increment, // 本拍窗口返回的有效元素数量。
    output logic [p_width-1:0] o_sum // 加入本拍元素数后的接收计数。
);
    // 原生定宽加法直接映射到 FPGA CARRY4 进位链，节省前缀树与归约 LUT。
    assign o_sum = i_value + p_width'(i_increment);
endmodule

`default_nettype wire
