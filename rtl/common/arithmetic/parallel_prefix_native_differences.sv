// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 两个位段并行执行普通无符号减法，各段扩展的最高位保存借位。
(* keep_hierarchy = "yes" *)
module parallel_prefix_native_differences #(
    parameter int unsigned p_low_width = 17,
    parameter int unsigned p_high_width = 17
) (
    input wire logic [p_low_width-1:0] i_low_a, // 低位段被减数
    input wire logic [p_low_width-1:0] i_low_b, // 低位段减数
    input wire logic [p_high_width-1:0] i_high_a, // 高位段被减数
    input wire logic [p_high_width-1:0] i_high_b, // 高位段减数
    output logic [p_low_width-1:0] o_low_difference, // 低位段差值与借位
    output logic [p_high_width-1:0] o_high_difference // 高位段差值与借位
);
    if (p_low_width < 24 && p_high_width <= 24) begin : g_packed
        (* use_dsp = "yes" *) logic [47:0] packed_difference;

        // 低段上方的全一位吸收借位，确保两个定宽结果相互独立。
        assign packed_difference = {{(24-p_high_width){1'b0}}, i_high_a, {(24-p_low_width){1'b1}}, i_low_a}
                                 - {{(24-p_high_width){1'b0}}, i_high_b, {(24-p_low_width){1'b0}}, i_low_b};
        // 另一段含未知值时独立计算，保留原接口的四态传播行为。
        assign o_low_difference = ((^{i_high_a, i_high_b}) === 1'bx) ? (i_low_a - i_low_b) : packed_difference[p_low_width-1:0];
        assign o_high_difference = ((^{i_low_a, i_low_b}) === 1'bx) ? (i_high_a - i_high_b) : packed_difference[24+:p_high_width];
    end else begin : g_wide
        (* use_dsp = "simd" *) logic [p_low_width-1:0] low_difference;
        (* use_dsp = "simd" *) logic [p_high_width-1:0] high_difference;

        // 超出打包范围的位宽分别计算两个定宽差值。
        assign low_difference = i_low_a - i_low_b;
        assign high_difference = i_high_a - i_high_b;
        assign o_low_difference = low_difference;
        assign o_high_difference = high_difference;
    end
endmodule

`default_nettype wire
