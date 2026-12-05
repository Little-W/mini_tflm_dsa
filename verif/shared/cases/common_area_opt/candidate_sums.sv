`default_nettype none
// 并行执行两段无符号加法，使用逻辑资源实现。
(* keep_hierarchy = "yes" *)
module candidate_sums #(
    parameter int unsigned p_low_width = 17,
    parameter int unsigned p_high_width = 17
) (
    input wire logic [p_low_width-1:0] i_low_a, i_low_b, // 低位段两个加数
    input wire logic [p_high_width-1:0] i_high_a, i_high_b, // 高位段两个加数
    (* use_dsp = "no" *) output logic [p_low_width-1:0] o_low_sum, // 低位段和值
    (* use_dsp = "no" *) output logic [p_high_width-1:0] o_high_sum // 高位段和值
);
    assign o_low_sum = i_low_a + i_low_b;
    assign o_high_sum = i_high_a + i_high_b;
endmodule
`default_nettype wire
