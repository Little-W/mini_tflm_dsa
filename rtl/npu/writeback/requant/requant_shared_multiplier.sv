// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// =============================================================================
// 模块名: requant_shared_multiplier
// 功能说明:
//   共享 4 个 16 位乘法部分积，统一支持常规 INT8/INT16 的 32x32 有符号乘积运算
//   以及 NMSIS 宽模式下 48 位有效累加值与 Q15 舍入系数的乘法运算。
// 关键流水与面积/时序优化:
//   - 第 1 级: 锁存输入累加值与可选延迟乘数/Q15 舍入系数。
//   - 第 2 级: 并行计算 4 路部分积寄存器（映射至 4 个 DSP48E1）。
//   - 第 3 级: 采用 3:2 进位保留加法器 (CSA) 避免 DSP 后级联，再以单条 48 位
//              原生加法器（映射至 Xilinx CARRY4 进位链）完成高位求和并寄存输出。
// =============================================================================
module requant_shared_multiplier #(
    parameter bit p_delayed_parameters = 1'b0, // 1: 乘数在数据接收后的下一有效边沿到达; 0: 同拍到达
    parameter bit p_enable_wide        = 1'b1  // 1: 支持 NMSIS 64 位宽输入模式; 0: 仅常规 32x32 乘积
) (
    input  wire logic               clk,                 // 工作时钟
    input  wire logic               i_en,                // 流水线推进使能（高有效）
    input  wire logic               i_wide_mode,         // 宽输入模式选择（1: NMSIS 64位累加值与Q15系数）
    input  wire logic signed [31:0] i_value,             // 常规 Q31 模式的 32 位有符号累加值
    input  wire logic signed [63:0] i_wide_value,        // 宽模式下的 64 位有符号累加值
    input  wire logic signed [31:0] i_multiplier,        // 32 位有符号量化乘数（宽模式下同时用于生成 Q15 系数）
    output wire logic signed [63:0] o_product            // 已寄存的 64 位有符号完整乘积输出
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
    logic [47:0]        upper_sum;
    logic               unused_upper_carry;
    logic signed [63:0] product_q;

    // -------------------------------------------------------------------------
    // 第 1 级: 寄存累加值与乘数/系数
    // -------------------------------------------------------------------------
    generate
        if (p_enable_wide) begin : g_wide_input
            always_ff @(posedge clk) begin
                if (i_en) begin
                    value_q          <= i_wide_mode ? i_wide_value[47:0] : {{16{i_value[31]}}, i_value};
                    wide_q           <= i_wide_mode;
                    wide_high_sign_q <= i_wide_value[63] && (|i_wide_value[47:0]);
                end
            end
            // 乘数按最近偶数规则舍入为有符号 Q15 系数，并对正向饱和限幅。
            wire logic       factor_inc    = i_multiplier[15] && ((|i_multiplier[14:0]) || i_multiplier[16]);
            wire logic [7:0] factor_lo_p1  = i_multiplier[23:16] + 8'd1;
            wire logic [7:0] factor_hi_p1  = i_multiplier[31:24] + 8'd1;
            wire logic       factor_lo_all = &i_multiplier[23:16];
            assign factor_input = (i_multiplier[31:16] == 16'h7fff) ? 16'h7fff :
                {(factor_inc && factor_lo_all) ? factor_hi_p1 : i_multiplier[31:24],
                 factor_inc ? factor_lo_p1 : i_multiplier[23:16]};
        end else begin : g_std_input
            logic [31:0] std_value_q;
            always_ff @(posedge clk) begin
                if (i_en) begin
                    std_value_q <= i_value;
                end
            end
            assign value_q          = {{16{std_value_q[31]}}, std_value_q};
            assign wide_q           = 1'b0;
            assign wide_high_sign_q = 1'b0;
            assign factor_input     = 16'd0;
        end
    endgenerate

    generate
        if (p_delayed_parameters) begin : g_delayed_multiplier
            assign multiplier_selected = i_multiplier;
            assign signed_factor       = factor_input;
        end else begin : g_saved_multiplier
            always_ff @(posedge clk) begin
                if (i_en) begin
                    multiplier_q <= i_multiplier;
                    if (p_enable_wide) begin
                        factor_q <= factor_input;
                    end
                end
            end
            assign multiplier_selected = multiplier_q;
            assign signed_factor       = p_enable_wide ? factor_q : 16'd0;
        end
    endgenerate

    // 宽输入含未知位时保留原乘积运算的未知值传播语义。
    always_comb begin
        low_a = $signed({1'b0, value_q[15:0]});
`ifndef SYNTHESIS
        if (p_enable_wide) begin
            case (^{wide_high_sign_q, value_q})
                1'b0, 1'b1: begin end
                default: begin
                    if (wide_q) begin
                        low_a = 'x;
                    end
                end
            endcase
        end
`endif
    end

    assign low_b      = (p_enable_wide && wide_q) ? $signed({signed_factor[15], signed_factor}) :
                                                    $signed({1'b0, multiplier_selected[15:0]});
    assign low_high_a = (p_enable_wide && wide_q) ? $signed({1'b0, value_q[31:16]}) :
                                                    $signed({1'b0, value_q[15:0]});
    assign low_high_b = (p_enable_wide && wide_q) ? $signed({signed_factor[15], signed_factor}) :
                                                    $signed({multiplier_selected[31], multiplier_selected[31:16]});
    assign high_low_a = (p_enable_wide && wide_q) ? $signed({wide_high_sign_q, value_q[47:32]}) :
                                                    $signed({value_q[31], value_q[31:16]});
    assign high_low_b = (p_enable_wide && wide_q) ? $signed({signed_factor[15], signed_factor}) :
                                                    $signed({1'b0, multiplier_selected[15:0]});
    assign high_a     = (p_enable_wide && wide_q) ? 16'sd0 : $signed(value_q[31:16]);
    assign high_b     = (p_enable_wide && wide_q) ? 16'sd0 : $signed(multiplier_selected[31:16]);

    // -------------------------------------------------------------------------
    // 第 2 级: 计算并寄存 4 路部分积
    // -------------------------------------------------------------------------
    always_ff @(posedge clk) begin
        if (i_en) begin
            if (p_enable_wide) begin
                wide_product_q <= wide_q;
            end
            partial_low      <= 32'(low_a * low_b);
            partial_low_high <= 33'(low_high_a * low_high_b);
            partial_high_low <= 33'(high_low_a * high_low_b);
            partial_high     <= high_a * high_b;
        end
    end

    // -------------------------------------------------------------------------
    // 第 3 级: 3:2 CSA + 原生 48 位 CARRY4 加法器求和并寄存输出
    // -------------------------------------------------------------------------
    always_comb begin
        if (p_enable_wide && wide_product_q) begin
            base_upper        = {{32{partial_low[31]}}, partial_low[31:16]};
            high_low_extended = {partial_high_low[31:0], 16'b0};
        end else begin
            base_upper        = {partial_high, partial_low[31:16]};
            high_low_extended = {{15{partial_high_low[32]}}, partial_high_low};
        end
    end

    assign low_high_extended = {{15{partial_low_high[32]}}, partial_low_high};

    // 3:2 压缩避免综合器在 DSP48E1 之间串接后级加法器，单级 48 位进位链由 CARRY4 实现。
    assign csa_sum   = base_upper ^ low_high_extended ^ high_low_extended;
    assign csa_carry = {(base_upper[46:0] & low_high_extended[46:0]) |
                        (base_upper[46:0] & high_low_extended[46:0]) |
                        (low_high_extended[46:0] & high_low_extended[46:0]), 1'b0};

    logic [47:0] upper_sum_fast;
    generate
        if (p_enable_wide) begin : g_cpa_16x3
            // 16/16/16 carry-select (4 CARRY4s) to absorb wide-mode mux before CSA within depth 10.
            wire logic [16:0] cpa_s0   = {1'b0, csa_sum[15:0]}  + {1'b0, csa_carry[15:0]};
            wire logic [16:0] cpa_s1_0 = {1'b0, csa_sum[31:16]} + {1'b0, csa_carry[31:16]};
            wire logic [17:0] cpa_s1_1_ext = {1'b0, csa_sum[31:16], 1'b1} + {1'b0, csa_carry[31:16], 1'b1};
            wire logic [15:0] cpa_s2_0     = csa_sum[47:32] + csa_carry[47:32];
            wire logic [16:0] cpa_s2_1_ext = {csa_sum[47:32], 1'b1} + {csa_carry[47:32], 1'b1};
            wire logic        cpa_c1       = cpa_s0[16] ? cpa_s1_1_ext[17] : cpa_s1_0[16];
            wire logic        _unused_cpa_lsb = cpa_s1_1_ext[0] & cpa_s2_1_ext[0];
            assign upper_sum_fast = {
                cpa_c1     ? cpa_s2_1_ext[16:1] : cpa_s2_0,
                cpa_s0[16] ? cpa_s1_1_ext[16:1] : cpa_s1_0[15:0],
                cpa_s0[15:0]
            };
        end else begin : g_cpa_28_20
            // 28/20 carry-select (7 CARRY4s, depth <= 10) saves 4 bits of duplicated adder/mux per standard lane vs 24/24.
            wire logic [28:0] cpa_lo  = {1'b0, csa_sum[27:0]} + {1'b0, csa_carry[27:0]};
            wire logic [19:0] cpa_hi0 = csa_sum[47:28] + csa_carry[47:28];
            wire logic [20:0] cpa_hi1_ext = {csa_sum[47:28], 1'b1} + {csa_carry[47:28], 1'b1};
            wire logic        _unused_cpa_hi1_lsb = cpa_hi1_ext[0];
            assign upper_sum_fast = {cpa_lo[28] ? cpa_hi1_ext[20:1] : cpa_hi0, cpa_lo[27:0]};
        end
    endgenerate
    assign unused_upper_carry = 1'b0;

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
            product_q <= $signed({upper_sum, partial_low[15:0]});
        end
    end
    assign o_product = product_q;
endmodule

`default_nettype wire
