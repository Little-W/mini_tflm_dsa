`default_nettype none
// 将两段无符号减法打包到一个算术表达式，结果按各段位宽截断。
module packed_differences #(
    parameter int unsigned p_low_width = 17,
    parameter int unsigned p_high_width = 17
) (
    input wire logic [p_low_width-1:0] i_low_a, i_low_b, // 低位段被减数和减数
    input wire logic [p_high_width-1:0] i_high_a, i_high_b, // 高位段被减数和减数
    output logic [p_low_width-1:0] o_low_difference, // 低位段差值
    output logic [p_high_width-1:0] o_high_difference // 高位段差值
);
    generate
        if (p_low_width < 24 && p_high_width <= 24) begin : g_packed
            (* use_dsp = "yes" *) logic [47:0] value;
            // 低位段上方的全一位吸收借位，使两段互不干扰。
            assign value = {{(24-p_high_width){1'b0}}, i_high_a, {(24-p_low_width){1'b1}}, i_low_a}
                         - {{(24-p_high_width){1'b0}}, i_high_b, {(24-p_low_width){1'b0}}, i_low_b};
            assign o_low_difference = value[p_low_width-1:0];
            assign o_high_difference = value[24+:p_high_width];
        end else begin : g_wide
            assign o_low_difference = i_low_a - i_low_b;
            assign o_high_difference = i_high_a - i_high_b;
        end
    endgenerate
endmodule
`default_nettype wire
