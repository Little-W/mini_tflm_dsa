// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 比较坐标加法结果的高位，结果保留 p_width 位。
module ia_ordered_coordinate_equal #(
    parameter int unsigned p_width = 32,
    parameter int unsigned p_low_width = 4
) (
    input  wire logic [p_width-1:0] i_a /* 待比较坐标加法的第一个操作数 */,
    input  wire logic [p_width-1:0] i_b /* 待比较坐标加法的第二个操作数 */,
    input  wire logic [p_width-p_low_width-1:0] i_target /* 坐标和去掉低位后的目标值 */,
    output logic o_equal /* 坐标和的高位与目标值相同 */
);
    logic [p_width-1:0] coord_sum;
    assign coord_sum = i_a + i_b;
    assign o_equal = (coord_sum[p_width-1:p_low_width] == i_target);
endmodule

`default_nettype wire
