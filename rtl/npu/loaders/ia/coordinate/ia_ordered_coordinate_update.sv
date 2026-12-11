// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 比较配置接收前后的分块坐标。
module ia_ordered_coordinate_update #(
    parameter int unsigned p_width = 32,
    parameter int unsigned p_low_width = 4,
    parameter bit p_preserve_increment_groups = 1'b1 // 保留参数接口兼容
) (
    input  wire logic i_update, // 本周期接收新的坐标基值。
    input  wire logic [p_width-1:0] i_base, // 当前保存的坐标基值。
    input  wire logic [p_width-1:0] i_next_base, // 配置提供的新坐标基值。
    input  wire logic [p_width-1:0] i_offset, // 两个坐标共同使用的请求偏移量。
    output logic o_equal // 接收配置前后的坐标属于同一个分块。
);
    logic update_equal;

    ia_ordered_coordinate_same #(
        .p_width(p_width), .p_low_width(p_low_width),
        .p_preserve_increment_groups(p_preserve_increment_groups)
    ) u_updated_coordinate (
        .i_base_a(i_base), .i_base_b(i_next_base), .i_offset(i_offset),
        .o_equal(update_equal)
    );

    assign o_equal = !i_update || update_equal;
endmodule

`default_nettype wire
