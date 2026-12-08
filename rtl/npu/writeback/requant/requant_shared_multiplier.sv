// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// =============================================================================
// 模块名: requant_shared_multiplier
// 功能说明:
//   共享 4 个 16 位乘法部分积，统一支持常规 INT8/INT16 的 32x32 有符号乘积运算
//   以及 NMSIS 宽模式下 48 位有效累加值与 Q15 舍入系数的乘法运算。
// 关键流水与时序优化:
//   - 第 1 级: 锁存输入累加值与可选延迟乘数/Q15 舍入系数。
//   - 第 2 级: 并行计算 4 路部分积寄存器（映射至 4 个 DSP48E1）。
//   - 第 3 级: 采用 3:2 进位保留加法器 (CSA) 避免 DSP 后级联，再以 7 段
//              （6x7 位 + 1x6 位）并行进位选择加法器完成 48 位高位求和并寄存输出；
//              通过单级带进位加法形式避免串行 "+1" 进位链，并保留段间前缀节点，
//              显著压缩组合逻辑级数。
// =============================================================================
module requant_shared_multiplier #(
    parameter bit p_delayed_parameters = 1'b0 // 1: 乘数在数据接收后的下一有效边沿到达; 0: 同拍到达
) (
    input  wire logic               clk,                 // 工作时钟
    input  wire logic               i_en,                // 流水线推进使能（高有效）
    input  wire logic               i_wide_mode,         // 宽输入模式选择（1: NMSIS 64位累加值与Q15系数）
    input  wire logic signed [31:0] i_value,             // 常规 Q31 模式的 32 位有符号累加值
    input  wire logic signed [63:0] i_wide_value,        // 宽模式下的 64 位有符号累加值
    input  wire logic signed [31:0] i_multiplier,        // 常规模式的 32 位有符号乘数
    input  wire logic signed [31:0] i_factor_multiplier, // 宽模式下用于生成 Q15 系数的 32 位有符号乘数
    output logic signed      [63:0] o_product            // 已寄存的 64 位有符号完整乘积输出
);
    logic [47:0]        value_q;
    logic               wide_q;
    logic               wide_product_q;
    logic               wide_high_sign_q;
    logic signed [31:0] multiplier_q;
    logic signed [31:0] multiplier_selected;
    logic [15:0]        signed_factor;
    logic [15:0]        factor_input;
    logic [15:0]        factor_q;

    logic [31:0]        partial_low;
    logic signed [32:0] partial_low_high;
    logic signed [32:0] partial_high_low;
    logic signed [31:0] partial_high;

    logic signed [16:0] low_a;
    logic signed [16:0] low_b;
    logic signed [16:0] low_high_a;
    logic signed [16:0] low_high_b;
    logic signed [16:0] high_low_a;
    logic signed [16:0] high_low_b;
    logic signed [15:0] high_a;
    logic signed [15:0] high_b;

    logic [47:0]        base_upper;
    logic [47:0]        low_high_extended;
    logic [47:0]        high_low_extended;
    logic [47:0]        csa_sum;
    logic [47:0]        csa_carry;
    logic [47:0]        upper_sum_fast;
    logic [47:0]        upper_sum;

    // 7 段并行进位选择: 6 段 7 位 (0..41) + 1 段 6 位 (42..47)，每段进位链仅 2 级 CARRY4
    logic [6:0]         seg_sum0 [6];
    logic [6:0]         seg_sum1 [6];
    logic [5:0]         seg6_sum0;
    logic [5:0]         seg6_sum1;
    logic [5:0]         seg_c0;
    logic [5:0]         seg_c1;
    logic               cin_s1;
    logic               cin_s2;
    logic               cin_s3;
    logic               g32;
    logic               p32;
    logic               g43;
    logic               p43;
    logic               g543;
    logic               p543;

    // -------------------------------------------------------------------------
    // 第 1 级: 寄存累加值与乘数/系数
    // -------------------------------------------------------------------------
    always_ff @(posedge clk) begin
        if (i_en) begin
            value_q          <= i_wide_mode ? i_wide_value[47:0] : {{16{i_value[31]}}, i_value};
            wide_q           <= i_wide_mode;
            wide_high_sign_q <= i_wide_value[63] && (|i_wide_value[47:0]);
        end
    end

    // 乘数按最近偶数规则舍入为有符号 Q15 系数，并对正向饱和限幅。
    assign factor_input = (i_factor_multiplier[31:16] == 16'h7fff) ? 16'h7fff :
        (i_factor_multiplier[31:16] +
         16'(i_factor_multiplier[15] && ((|i_factor_multiplier[14:0]) || i_factor_multiplier[16])));

    generate
        if (p_delayed_parameters) begin : g_delayed_multiplier
            assign multiplier_selected = i_multiplier;
            assign signed_factor       = factor_input;
        end else begin : g_saved_multiplier
            always_ff @(posedge clk) begin
                if (i_en) begin
                    multiplier_q <= i_multiplier;
                    factor_q     <= factor_input;
                end
            end
            assign multiplier_selected = multiplier_q;
            assign signed_factor       = factor_q;
        end
    endgenerate

    // 宽输入含未知位时保留原乘积运算的未知值传播语义。
    always_comb begin
        low_a = $signed({1'b0, value_q[15:0]});
`ifndef SYNTHESIS
        case (^{wide_high_sign_q, value_q})
            1'b0, 1'b1: begin end
            default: begin
                if (wide_q) begin
                    low_a = 'x;
                end
            end
        endcase
`endif
    end

    assign low_b      = wide_q ? $signed({signed_factor[15], signed_factor}) :
                                 $signed({1'b0, multiplier_selected[15:0]});
    assign low_high_a = wide_q ? $signed({1'b0, value_q[31:16]}) :
                                 $signed({1'b0, value_q[15:0]});
    assign low_high_b = wide_q ? $signed({signed_factor[15], signed_factor}) :
                                 $signed({multiplier_selected[31], multiplier_selected[31:16]});
    assign high_low_a = wide_q ? $signed({wide_high_sign_q, value_q[47:32]}) :
                                 $signed({value_q[31], value_q[31:16]});
    assign high_low_b = wide_q ? $signed({signed_factor[15], signed_factor}) :
                                 $signed({1'b0, multiplier_selected[15:0]});
    assign high_a     = wide_q ? 16'sd0 : $signed(value_q[31:16]);
    assign high_b     = wide_q ? 16'sd0 : $signed(multiplier_selected[31:16]);

    // -------------------------------------------------------------------------
    // 第 2 级: 计算并寄存 4 路部分积
    // -------------------------------------------------------------------------
    always_ff @(posedge clk) begin
        if (i_en) begin
            wide_product_q   <= wide_q;
            partial_low      <= 32'(low_a * low_b);
            partial_low_high <= 33'(low_high_a * low_high_b);
            partial_high_low <= 33'(high_low_a * high_low_b);
            partial_high     <= high_a * high_b;
        end
    end

    // -------------------------------------------------------------------------
    // 第 3 级: 3:2 CSA + 7 段并行进位选择加法器求和并寄存输出
    // -------------------------------------------------------------------------
    always_comb begin
        if (wide_product_q) begin
            base_upper        = {{32{partial_low[31]}}, partial_low[31:16]};
            high_low_extended = {partial_high_low[31:0], 16'b0};
        end else begin
            base_upper        = {partial_high, partial_low[31:16]};
            high_low_extended = {{15{partial_high_low[32]}}, partial_high_low};
        end
    end

    assign low_high_extended = {{15{partial_low_high[32]}}, partial_low_high};

    // 3:2 压缩避免综合器在 DSP48E1 之间串接后级加法器。
    assign csa_sum   = base_upper ^ low_high_extended ^ high_low_extended;
    assign csa_carry = {(base_upper[46:0] & low_high_extended[46:0]) |
                        (base_upper[46:0] & high_low_extended[46:0]) |
                        (low_high_extended[46:0] & high_low_extended[46:0]), 1'b0};

    // 前 6 段各 7 位，使用 {a,1'b1}+{b,1'b1} 将 cin=1 合并进单一进位链（仅 2 级 CARRY4）。
    generate
        for (genvar seg = 0; seg < 6; seg++) begin : g_upper_seg
            localparam int unsigned p_lo = seg * 7;
            assign {seg_c0[seg], seg_sum0[seg]} =
                {1'b0, csa_sum[p_lo +: 7]} + {1'b0, csa_carry[p_lo +: 7]};
            if (seg > 0) begin : g_cin1
                logic unused_lsb;
                assign {seg_c1[seg], seg_sum1[seg], unused_lsb} =
                    {1'b0, csa_sum[p_lo +: 7], 1'b1} + {1'b0, csa_carry[p_lo +: 7], 1'b1};
            end else begin : g_cin0_only
                assign seg_c1[seg]   = 1'b0;
                assign seg_sum1[seg] = 7'd0;
            end
        end
    endgenerate

    // 第 7 段（最高 6 位 [47:42]），无需进位输出。
    logic unused_seg6_lsb;
    assign seg6_sum0 = csa_sum[47:42] + csa_carry[47:42];
    assign {seg6_sum1, unused_seg6_lsb} = {csa_sum[47:42], 1'b1} + {csa_carry[47:42], 1'b1};

    // 并行前缀进位网络: 保留关键段间节点，使末端进位合并与选择在单级 LUT5 内完成。
    assign cin_s1 = seg_c0[0];
    assign cin_s2 = seg_c0[1] | (seg_c1[1] & seg_c0[0]);
    assign cin_s3 = seg_c0[2] | (seg_c1[2] & seg_c0[1]) | (seg_c1[2] & seg_c1[1] & seg_c0[0]);
    assign g32    = seg_c0[3] | (seg_c1[3] & seg_c0[2]);
    assign p32    = seg_c1[3] & seg_c1[2];
    assign g43    = seg_c0[4] | (seg_c1[4] & seg_c0[3]);
    assign p43    = seg_c1[4] & seg_c1[3];
    assign g543   = seg_c0[5] | (seg_c1[5] & seg_c0[4]) | (seg_c1[5] & seg_c1[4] & seg_c0[3]);
    assign p543   = seg_c1[5] & seg_c1[4] & seg_c1[3];

    assign upper_sum_fast[6:0]   = seg_sum0[0];
    assign upper_sum_fast[13:7]  = cin_s1                   ? seg_sum1[1] : seg_sum0[1];
    assign upper_sum_fast[20:14] = cin_s2                   ? seg_sum1[2] : seg_sum0[2];
    assign upper_sum_fast[27:21] = cin_s3                   ? seg_sum1[3] : seg_sum0[3];
    assign upper_sum_fast[34:28] = (g32  | (p32  & cin_s2)) ? seg_sum1[4] : seg_sum0[4];
    assign upper_sum_fast[41:35] = (g43  | (p43  & cin_s3)) ? seg_sum1[5] : seg_sum0[5];
    assign upper_sum_fast[47:42] = (g543 | (p543 & cin_s3)) ? seg6_sum1   : seg6_sum0;

    always_comb begin
        upper_sum = upper_sum_fast;
`ifndef SYNTHESIS
        case (^{base_upper, low_high_extended, high_low_extended})
            1'b0, 1'b1: begin end
            default: upper_sum = base_upper + low_high_extended + high_low_extended;
        endcase
`endif
    end

    always_ff @(posedge clk) begin
        if (i_en) begin
            o_product <= $signed({upper_sum, partial_low[15:0]});
        end
    end
endmodule

`default_nettype wire
