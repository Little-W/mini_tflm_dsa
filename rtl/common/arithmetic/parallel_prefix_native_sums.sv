// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 并行计算低位段与高位段的普通加法，各段位宽包含最高进位。
(* keep_hierarchy = "yes" *)
module parallel_prefix_native_sums #(
    parameter int unsigned p_low_width = 17,
    parameter int unsigned p_high_width = 17
) (
    input wire logic [p_low_width-1:0] i_low_a, // 低位段第一个操作数
    input wire logic [p_low_width-1:0] i_low_b, // 低位段第二个操作数
    input wire logic [p_high_width-1:0] i_high_a, // 高位段第一个操作数
    input wire logic [p_high_width-1:0] i_high_b, // 高位段第二个操作数
    output logic [p_low_width-1:0] o_low_sum, // 低位段和值及最高进位
    output logic [p_high_width-1:0] o_high_sum // 高位段和值及最高进位
);
    if (p_low_width < 24 && p_high_width <= 24) begin : g_packed
        (* use_dsp = "yes" *) logic [47:0] packed_sum;

        // 低段上方的零位吸收进位，确保两个定宽结果相互独立。
        assign packed_sum = {{(24-p_high_width){1'b0}}, i_high_a, {(24-p_low_width){1'b0}}, i_low_a}
                          + {{(24-p_high_width){1'b0}}, i_high_b, {(24-p_low_width){1'b0}}, i_low_b};
        // 另一段含未知值时独立计算，保留原接口的四态传播行为。
        assign o_low_sum = ((^{i_high_a, i_high_b}) === 1'bx) ? (i_low_a + i_low_b) : packed_sum[p_low_width-1:0];
        assign o_high_sum = ((^{i_low_a, i_low_b}) === 1'bx) ? (i_high_a + i_high_b) : packed_sum[24+:p_high_width];
    end else begin : g_wide
        (* use_dsp = "simd" *) logic [p_low_width-1:0] low_sum;
        (* use_dsp = "simd" *) logic [p_high_width-1:0] high_sum;

        // 超出打包范围的位宽分别计算两个定宽和值。
        assign low_sum = i_low_a + i_low_b;
        assign high_sum = i_high_a + i_high_b;
        assign o_low_sum = low_sum;
        assign o_high_sum = high_sum;
    end
endmodule

`default_nettype wire
