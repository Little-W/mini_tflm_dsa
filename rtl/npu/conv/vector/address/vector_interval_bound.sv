// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 检查有符号坐标是否位于给定左闭右开区间 [i_minimum, i_maximum)。
module vector_interval_bound (
    input wire logic signed [16:0] i_coordinate, // 待检查的有符号坐标
    input wire logic signed [16:0] i_minimum, // 有效坐标区间的左端点，包含该端点
    input wire logic signed [16:0] i_maximum, // 有效坐标区间的右端点，不包含该端点
    output logic o_inside // 当前坐标处于给定的左闭右开区间
);
    assign o_inside = (i_coordinate >= i_minimum) && (i_coordinate < i_maximum);
endmodule

`default_nettype wire
