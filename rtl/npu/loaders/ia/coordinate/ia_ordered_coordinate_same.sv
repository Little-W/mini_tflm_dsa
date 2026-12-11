// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 比较两个共用偏移量的坐标和去掉低位后是否相同。
module ia_ordered_coordinate_same #(
    parameter int unsigned p_width = 32,
    parameter int unsigned p_low_width = 4,
    parameter bit p_preserve_increment_groups = 1'b1 // 保留参数接口兼容
) (
    input  wire logic [p_width-1:0] i_base_a /* 第一组坐标的基值 */,
    input  wire logic [p_width-1:0] i_base_b /* 第二组坐标的基值 */,
    input  wire logic [p_width-1:0] i_offset /* 两组坐标共用的偏移量 */,
    output logic o_equal /* 两个坐标和去掉低位后相同 */
);
    logic [p_width-1:0] sum_a, sum_b;
    assign sum_a = i_base_a + i_offset;
    assign sum_b = i_base_b + i_offset;
    assign o_equal = (sum_a[p_width-1:p_low_width] == sum_b[p_width-1:p_low_width]);
endmodule

`default_nettype wire
