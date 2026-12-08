// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// =============================================================================
// 模块名: requant_round_add
// 功能说明:
//   计算量化商、输出零点偏移与 1 位舍入增量的完整定宽和 (i_a + i_b + i_increment)。
// 关键架构与时序优化:
//   - 将 35 位加法拆分为 5 段 7 位并行进位选择加法器，使用 {a,1'b1}+{b,1'b1}
//     单级带进位形式将每段进位链严格控制在 2 级 CARRY4 内，结合浅层并行前缀
//     选择网络将总组合级数压至 5~6 级。
// =============================================================================
(* keep_hierarchy = "yes" *)
module requant_round_add #(
    parameter int unsigned p_width     = 35, // 输入与输出数据位宽（默认 35 位）
    parameter int unsigned p_low_width = 18  // 兼容保留参数（不改变外部例化接口）
) (
    input  wire logic [p_width-1:0] i_a,         // 量化商的完整有符号扩展位值
    input  wire logic [p_width-1:0] i_b,         // 输出零点偏移的完整有符号扩展位值
    input  wire logic               i_increment, // 当前舍入要求加入的 1 位增量
    output logic      [p_width-1:0] o_sum        // 包含舍入增量的完整定宽加法结果
);
    localparam int unsigned p_seg_w   = 7;
    localparam int unsigned p_seg_cnt = (p_width + p_seg_w - 1) / p_seg_w;

    logic [p_width-1:0] calculated_sum;

    generate
        if ((p_width == 35) && (p_seg_cnt == 5)) begin : g_csa_35
            logic [p_seg_w-1:0] seg_sum0 [5];
            logic [p_seg_w-1:0] seg_sum1 [5];
            logic [4:0]         seg_c0;
            logic [4:0]         seg_c1;
            logic               cin_s1;
            logic               cin_s2;
            logic               g21;
            logic               p21;
            logic               g32;
            logic               p32;

            for (genvar seg = 0; seg < 5; seg++) begin : g_seg
                localparam int unsigned p_lo = seg * p_seg_w;
                logic unused_lsb;
                assign {seg_c0[seg], seg_sum0[seg]} =
                    {1'b0, i_a[p_lo +: p_seg_w]} + {1'b0, i_b[p_lo +: p_seg_w]};
                assign {seg_c1[seg], seg_sum1[seg], unused_lsb} =
                    {1'b0, i_a[p_lo +: p_seg_w], 1'b1} + {1'b0, i_b[p_lo +: p_seg_w], 1'b1};
            end

            assign cin_s1 = seg_c0[0] | (seg_c1[0] & i_increment);
            assign cin_s2 = seg_c0[1] | (seg_c1[1] & seg_c0[0]) |
                            (seg_c1[1] & seg_c1[0] & i_increment);
            assign g21    = seg_c0[2] | (seg_c1[2] & seg_c0[1]);
            assign p21    = seg_c1[2] & seg_c1[1];
            assign g32    = seg_c0[3] | (seg_c1[3] & seg_c0[2]);
            assign p32    = seg_c1[3] & seg_c1[2];

            assign calculated_sum[6:0]   = i_increment            ? seg_sum1[0] : seg_sum0[0];
            assign calculated_sum[13:7]  = cin_s1                 ? seg_sum1[1] : seg_sum0[1];
            assign calculated_sum[20:14] = cin_s2                 ? seg_sum1[2] : seg_sum0[2];
            assign calculated_sum[27:21] = (g21 | (p21 & cin_s1)) ? seg_sum1[3] : seg_sum0[3];
            assign calculated_sum[34:28] = (g32 | (p32 & cin_s2)) ? seg_sum1[4] : seg_sum0[4];
        end else begin : g_generic
            logic unused_co;
            assign {unused_co, calculated_sum} =
                {1'b0, i_a} + {1'b0, i_b} + {{p_width{1'b0}}, i_increment};
        end
    endgenerate

    always_comb begin
        o_sum = calculated_sum;
`ifndef SYNTHESIS
        case (^{i_a, i_b, i_increment})
            1'b0, 1'b1: begin end
            default: o_sum = i_a + i_b + p_width'(i_increment);
        endcase
`endif
    end
endmodule

`default_nettype wire
