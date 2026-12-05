`default_nettype none
// 并行执行两段无符号减法，使用逻辑资源实现。
(* keep_hierarchy = "yes" *)
module candidate_differences #(
    parameter int unsigned p_low_width = 17,
    parameter int unsigned p_high_width = 17
) (
    input wire logic [p_low_width-1:0] i_low_a, i_low_b, // 低位段被减数和减数
    input wire logic [p_high_width-1:0] i_high_a, i_high_b, // 高位段被减数和减数
    (* use_dsp = "no" *) output logic [p_low_width-1:0] o_low_difference, // 低位段差值
    (* use_dsp = "no" *) output logic [p_high_width-1:0] o_high_difference // 高位段差值
);
    assign o_low_difference = i_low_a - i_low_b;
    assign o_high_difference = i_high_a - i_high_b;
endmodule
`default_nettype wire
