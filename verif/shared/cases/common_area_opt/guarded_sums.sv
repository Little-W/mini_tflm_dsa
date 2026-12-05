`default_nettype none
// 并行计算两段和值，并保持两段输入的未知值相互隔离。
module guarded_sums #(
    parameter int unsigned p_low_width = 17,
    parameter int unsigned p_high_width = 17
) (
    input wire logic [p_low_width-1:0] i_low_a, i_low_b, // 低位段两个加数
    input wire logic [p_high_width-1:0] i_high_a, i_high_b, // 高位段两个加数
    output logic [p_low_width-1:0] o_low_sum, // 低位段和值
    output logic [p_high_width-1:0] o_high_sum // 高位段和值
);
    generate
        if (p_low_width < 24 && p_high_width <= 24) begin : g_packed
            (* use_dsp = "yes" *) logic [47:0] value;
            // 间隔位吸收低位段进位；未知值出现时分别计算两段。
            assign value = {{(24-p_high_width){1'b0}}, i_high_a, {(24-p_low_width){1'b0}}, i_low_a}
                         + {{(24-p_high_width){1'b0}}, i_high_b, {(24-p_low_width){1'b0}}, i_low_b};
            assign o_low_sum = ((^{i_high_a, i_high_b}) === 1'bx) ? (i_low_a + i_low_b) : value[p_low_width-1:0];
            assign o_high_sum = ((^{i_low_a, i_low_b}) === 1'bx) ? (i_high_a + i_high_b) : value[24+:p_high_width];
        end else begin : g_wide
            assign o_low_sum = i_low_a + i_low_b;
            assign o_high_sum = i_high_a + i_high_b;
        end
    endgenerate
endmodule
`default_nettype wire
