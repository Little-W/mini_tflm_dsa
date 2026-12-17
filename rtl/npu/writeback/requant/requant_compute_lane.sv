// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// =============================================================================
// 模块名: requant_compute_lane
// 功能说明:
//   NPU 重量化单通道计算流水线，统一支持 INT8、INT16 及 NMSIS 宽模式量化运算。
//   固定保持 7 个有效使能边沿 (REQUANT_LATENCY) 的输出延迟，确保与上层
//   vec_requant / shared_requant_manager 接口协议和数值精度完全一致。
// 关键流水结构:
//   - Stage 0~2: 乘积流水 (requant_shared_multiplier)，可选宽模式范围与移位错误检查。
//   - Stage 3~4: 粗/细两级右移与最近偶数舍入位生成 (requant_shift_pipeline)。
//   - Stage 5:   35 位商+零点偏移+舍入增量原生 CARRY4 求和 (requant_round_add)。
//   - Stage 6:   35 位原生有符号边界比较 + INT8/INT16 饱和裁剪并寄存输出。
// =============================================================================
module requant_compute_lane #(
    // 1: 同步参数存储在数据接收后的下一个有效边沿提供乘数和移位量; 0: 同拍提供
    parameter bit p_delayed_parameters   = 1'b0,
    // 1: 支持 NMSIS 64 位宽输入模式及范围错误检查; 0: 仅常规 32x32 通道
    parameter bit p_enable_wide          = 1'b1,
    // 1: 外部已按流水级数对齐偏移与激活上下限，省去本通道重复移位寄存器; 0: 通道内移位对齐
    parameter bit p_external_bounds      = 1'b0,
    // 1: 启用 vector_engine 标量旁路（仅 Lane 0：含 64-bit 乘积抽头、8-bit SR 与组合限幅复用）
    parameter bit p_enable_scalar_bypass = 1'b0,
    // 1: 宽模式 Q15 系数仅由 i_wide_multiplier 驱动
    parameter bit p_dedicated_wide_mult  = 1'b0
) (
    input  wire logic               clk,                 // 工作时钟
    input  wire logic               rst_n,               // 异步低有效复位
    input  wire logic               i_en,                // 推进本通道量化流水寄存器的使能信号
    input  wire logic               i_clear,             // 同步清除当前量化流水有效状态
    input  wire logic               i_valid,             // 当前输入待量化累加结果有效标志
    input  wire logic               i_lane_enable,       // 当前通道参与本次量化运算的掩码使能
    input  wire logic signed [31:0] i_value,             // 待重新量化的 32 位有符号累加值
    input  wire logic               i_wide_mode,   // 宽输入模式选择（1: NMSIS 64位累加值与Q15系数）
    input  wire logic signed [63:0] i_wide_value, // NMSIS 宽模式 64 位有符号累加值
    input  wire logic signed [6:0]  i_wide_shift,  // NMSIS 量化位移（用于范围合法性检查）
    input  wire logic signed [31:0] i_multiplier,                 // 本次量化使用的 32 位有符号乘数
    input  wire logic [6:0]         i_amount,            // 乘积的总算术右移位数
    input  wire logic               i_s16,               // 当前结果选择 16 位输出格式标志
    input  wire logic signed [31:0] i_dst_offset,        // 舍入后加入的输出零点偏移
    input  wire logic signed [31:0] i_activation_min,    // 当前输出激活的最小允许值
    input  wire logic signed [31:0] i_activation_max,    // 当前输出激活的最大允许值
    output wire logic                    o_valid,             // 当前量化流水输出有效标志
    output wire logic                    o_wide_error,        // NMSIS 累加值、位移或限幅范围无效错误标志
    output wire logic signed [7:0]       o_s8,                // 裁剪后的 8 位有符号量化结果
    output wire logic signed [15:0]      o_s16,               // 裁剪后的 16 位有符号量化结果
    // 标量旁路接口（p_enable_scalar_bypass=1 时有效，与矩阵/DW/S16 严格互斥）
    input  wire logic               i_scalar_bypass_en   = 1'b0,
    input  wire logic               i_scalar_shift_only  = 1'b0,
    input  wire logic signed [31:0] i_scalar_shift_val   = 32'sd0,
    input  wire logic               i_scalar_sr_en       = 1'b0,
    input  wire logic [7:0]         i_scalar_sr_rand8    = 8'd0,
    input  wire logic signed [31:0] i_scalar_offset      = 32'sd0,
    input  wire logic signed [31:0] i_scalar_min         = 32'sd0,
    input  wire logic signed [31:0] i_scalar_max         = 32'sd0,
    input  wire logic signed [31:0] i_wide_multiplier    = 32'sd0,
    output wire logic signed [63:0]      o_scalar_product,
    output wire logic signed [31:0]      o_rounded,
    output wire logic signed [7:0]       o_scalar_floor_s8,
    output wire logic signed [7:0]       o_scalar_shift_rounded_s8,
    output wire logic signed [7:0]       o_scalar_clamped_s8
);
    //! 0. 算术与流水信号
    //! ------------------

    localparam int p_stages        = requant_pkg::REQUANT_LATENCY;
    localparam int p_amount_stages = p_delayed_parameters ? 2 : 3;

    logic               arithmetic_en;
    logic [p_stages-1:0] valid_q;
    logic [p_stages-2:0] lane_enable_q;
    logic [p_stages-1:0] wide_error_q;
    logic [p_stages-2:0] wide_mode_q;
    logic signed [31:0] active_offset;
    logic signed [31:0] active_min;
    logic signed [31:0] active_max;
    logic               wide_error_s1_q;
    logic [6:0]         amount_q [p_amount_stages];
    logic signed [33:0] shift_o_comb_quotient;
    logic               shift_o_comb_increment;
    logic               shift_i_sr_en;

    logic               product_i_en;
    logic signed [31:0] product_i_a;
    logic signed [31:0] product_i_b;
    logic signed [63:0] product_o_product;

    logic               shift_i_en;
    logic signed [63:0] shift_i_product;
    logic [6:0]         shift_i_amount;
    logic signed [33:0] shift_o_quotient;
    logic               shift_o_increment;

    logic signed [34:0] rounded_q;
    logic signed [34:0] round_value;
    logic signed [34:0] offset_value;
    logic               below_min;
    logic               above_max;
    logic               s16_below;
    logic               s16_above;
    logic               s8_below;
    logic               s8_above;

    //! 1. 接收数据与参数
    //! ------------------

    // Datapath FFs are qualified by valid_q (cleared on !rst_n/i_clear); omit rst_n/i_clear from CE to cut fanout & reset cones.
    assign arithmetic_en = i_en;
    assign o_valid       = valid_q[p_stages-1];
    assign o_wide_error  = p_enable_wide ? wide_error_q[p_stages-1] : 1'b0;

    assign product_i_en    = arithmetic_en;
    assign product_i_a     = i_value;
    assign product_i_b     = i_multiplier;
    assign shift_i_en      = arithmetic_en;
    assign shift_i_product = (p_enable_scalar_bypass && i_scalar_bypass_en && i_scalar_shift_only) ?
        {{32{i_scalar_shift_val[31]}}, i_scalar_shift_val} : product_o_product;
    assign shift_i_amount  = (p_enable_scalar_bypass && i_scalar_bypass_en && i_scalar_shift_only) ?
        {1'b0, i_amount[5:0]} : amount_q[p_amount_stages-1];

    requant_shared_multiplier #(
        .p_delayed_parameters  (p_delayed_parameters),
        .p_enable_wide         (p_enable_wide),
        .p_dedicated_wide_mult (p_dedicated_wide_mult)
    ) u_product (
        .clk                 (clk),
        .i_en                (product_i_en),
        .i_wide_mode         (i_wide_mode),
        .i_value             (product_i_a),
        .i_wide_value        (i_wide_value),
        .i_multiplier        (product_i_b),
        .i_wide_multiplier   (i_wide_multiplier),
        .o_product           (product_o_product)
    );

    always_ff @(posedge clk) begin
        if (arithmetic_en) begin
            amount_q[0] <= i_amount;
            for (int stage = 1; stage < p_amount_stages; stage++) begin
                amount_q[stage] <= amount_q[stage-1];
            end
        end
    end

    generate
        if (p_enable_scalar_bypass) begin : g_scalar_sr_pipe
            logic [p_amount_stages-1:0] scalar_sr_en_q;
            always_ff @(posedge clk) begin
                if (arithmetic_en) begin
                    scalar_sr_en_q[0] <= i_scalar_bypass_en && i_scalar_sr_en;
                    for (int stage = 1; stage < p_amount_stages; stage++) begin
                        scalar_sr_en_q[stage] <= scalar_sr_en_q[stage-1];
                    end
                end
            end
            assign shift_i_sr_en = (i_scalar_bypass_en && !i_scalar_shift_only) ?
                scalar_sr_en_q[p_amount_stages-1] : 1'b0;
        end else begin : g_no_scalar_sr_pipe
            assign shift_i_sr_en = 1'b0;
            wire logic _unused_scalar_sr = &{1'b0, i_scalar_sr_en};
        end
    endgenerate

    generate
        if (p_external_bounds) begin : g_ext_bounds
            assign active_offset      = i_dst_offset;
            assign active_min         = i_activation_min;
            assign active_max         = i_activation_max;
        end else begin : g_int_bounds
            logic signed [31:0] offset_q  [p_stages-2];
            logic signed [31:0] minimum_q [p_stages-1];
            logic signed [31:0] maximum_q [p_stages-1];
            always_ff @(posedge clk) begin
                if (arithmetic_en) begin
                    offset_q[0]  <= i_s16 ? 32'sd0 : i_dst_offset;
                    minimum_q[0] <= i_activation_min;
                    maximum_q[0] <= i_activation_max;
                    for (int stage = 1; stage < p_stages-2; stage++) begin
                        offset_q[stage] <= offset_q[stage-1];
                    end
                    for (int stage = 1; stage < p_stages-1; stage++) begin
                        minimum_q[stage] <= minimum_q[stage-1];
                        maximum_q[stage] <= maximum_q[stage-1];
                    end
                end
            end
            assign active_offset      = offset_q[p_stages-3];
            assign active_min         = minimum_q[p_stages-2];
            assign active_max         = maximum_q[p_stages-2];
        end
    endgenerate

    requant_shift_pipeline #(
        .p_enable_scalar_sr (p_enable_scalar_bypass)
    ) u_shift (
        .clk              (clk),
        .i_en             (shift_i_en),
        .i_product        (shift_i_product),
        .i_amount         (shift_i_amount),
        .i_sr_en          (shift_i_sr_en),
        .i_sr_rand8       (i_scalar_sr_rand8),
        .o_quotient       (shift_o_quotient),
        .o_increment      (shift_o_increment),
        .o_comb_quotient  (shift_o_comb_quotient),
        .o_comb_increment (shift_o_comb_increment)
    );

    //! 2. 舍入并保存偏移结果
    //! ----------------------

    // 34 位商、32 位偏移和舍入增量的完整和使用 35 位有符号数保存。
    // INT16 的输出零点为零，偏移随流水保持与数据对应。
    assign offset_value = (p_enable_scalar_bypass && i_scalar_bypass_en) ?
        {{3{i_scalar_offset[31]}}, i_scalar_offset} :
        {{3{active_offset[31]}}, active_offset};

    requant_round_add u_round_offset (
        .i_a         ({shift_o_quotient[33], shift_o_quotient}),
        .i_b         (offset_value),
        .i_increment (shift_o_increment),
        .o_sum       (round_value)
    );

    always_ff @(posedge clk) begin
        if (arithmetic_en) begin
            rounded_q <= round_value;
        end
    end

    //! 3. 裁剪输出并传递有效位
    //! ------------------------

    generate
        if (p_external_bounds) begin : g_ext_clamp_cmp
            // vec_requant 外部限幅已饱和为 16-bit 有符号数，复用 s16_below/s16_above 后仅需 16-bit 比较。
            assign below_min = s16_below ? 1'b1 : (s16_above ? 1'b0 : ($signed(rounded_q[15:0]) < $signed(active_min[15:0])));
            assign above_max = s16_above ? 1'b1 : (s16_below ? 1'b0 : ($signed(active_max[15:0]) < $signed(rounded_q[15:0])));
        end else begin : g_full_clamp_cmp
            assign below_min = $signed(rounded_q) < $signed({{3{active_min[31]}}, active_min});
            assign above_max = $signed({{3{active_max[31]}}, active_max}) < $signed(rounded_q);
        end
    endgenerate

    logic scalar_below_min, scalar_above_max;
    generate
        if (p_enable_scalar_bypass) begin : g_scalar_clamp_cmp
            wire logic signed [34:0] scalar_min_ext = {{3{i_scalar_min[31]}}, i_scalar_min};
            wire logic signed [34:0] scalar_max_ext = {{3{i_scalar_max[31]}}, i_scalar_max};
            assign scalar_below_min = $signed(round_value) < $signed(scalar_min_ext);
            assign scalar_above_max = $signed(round_value) > $signed(scalar_max_ext);
        end else begin : g_no_scalar_clamp_cmp
            assign scalar_below_min = 1'b0;
            assign scalar_above_max = 1'b0;
        end
    endgenerate

    assign o_scalar_product          = p_enable_scalar_bypass ? product_o_product : 64'sd0;
    assign o_rounded                 = rounded_q[31:0];
    wire logic _unused_shift_comb    = &{1'b0, shift_o_comb_quotient, shift_o_comb_increment};
    assign o_scalar_floor_s8         = p_enable_scalar_bypass ? shift_o_quotient[7:0] : 8'sd0;
    assign o_scalar_shift_rounded_s8 = p_enable_scalar_bypass ?
        (shift_o_quotient[7:0] + 8'(shift_o_increment)) : 8'sd0;
    assign o_scalar_clamped_s8       = p_enable_scalar_bypass ?
        (scalar_below_min ? i_scalar_min[7:0] : scalar_above_max ? i_scalar_max[7:0] : round_value[7:0]) : 8'sd0;

    // 已知值使用符号位与高位一致性快速检测；仿真未知态保留完整关系比较。
    always_comb begin
        s16_below = rounded_q[34] && !(&rounded_q[33:15]);
        s16_above = !rounded_q[34] && (|rounded_q[33:15]);
        s8_below  = rounded_q[34] && !(&rounded_q[33:7]);
        s8_above  = !rounded_q[34] && (|rounded_q[33:7]);
`ifndef SYNTHESIS
        case (^rounded_q)
            1'b0, 1'b1: begin end
            default: begin
                s16_below = rounded_q < -35'sd32768;
                s16_above = rounded_q > 35'sd32767;
                s8_below  = rounded_q < -35'sd128;
                s8_above  = rounded_q > 35'sd127;
            end
        endcase
`endif
    end

    // 有效位与尾列掩码随算术共同暂停，复位或清除时清空整条流水。
    wire logic wide_bounds_err_s6 = p_enable_wide && p_external_bounds &&
        wide_mode_q[p_stages-2] && ($signed(active_min[15:0]) > $signed(active_max[15:0]));
    wire logic wide_err_s6 = p_enable_wide && (wide_error_q[p_stages-2] || wide_bounds_err_s6);

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            valid_q         <= '0;
            wide_error_s1_q <= 1'b0;
            wide_error_q    <= '0;
            wide_mode_q     <= '0;
        end else if (i_clear) begin
            valid_q         <= '0;
            wide_error_s1_q <= 1'b0;
            wide_error_q    <= '0;
            wide_mode_q     <= '0;
        end else if (i_en) begin
            valid_q <= {valid_q[p_stages-2:0], i_valid};
            if (p_enable_wide) begin
                wide_error_s1_q <= (i_valid && i_wide_mode) &&
                    ((i_wide_value[63:47] != {17{i_wide_value[47]}}) ||
                     (i_wide_shift < -7'sd31) || (i_wide_shift > 7'sd7) ||
                     (!p_external_bounds && ($signed(i_activation_min) > $signed(i_activation_max))));
                wide_error_q <= {wide_err_s6, wide_error_q[p_stages-3:1], wide_error_s1_q, 1'b0};
                wide_mode_q  <= p_external_bounds ? {wide_mode_q[p_stages-3:0], i_valid && i_wide_mode} : '0;
            end else begin
                wide_error_s1_q <= 1'b0;
                wide_error_q    <= '0;
                wide_mode_q     <= '0;
            end
        end
    end

    // lane_enable_q and clamped output payloads are qualified by valid_q;
    // omitting async reset lets lane_enable_q infer SRL16E and removes FDCE control-set fanout.
    // Under p_external_bounds (vec_requant), S8 and S16 outputs are mutually exclusive per beat,
    // so merge s8_q/s16_q into a single 16-bit clamped_q register.
    generate
        if (p_external_bounds) begin : g_merged_clamped_out
            logic [p_stages-2:0] s16_pipe_q;
            logic signed [15:0]  clamped_q;
            always_ff @(posedge clk) begin
                if (i_en) begin
                    lane_enable_q <= {lane_enable_q[p_stages-3:0], i_valid && i_lane_enable};
                    s16_pipe_q    <= {s16_pipe_q[p_stages-3:0], i_s16};
                    if (!lane_enable_q[p_stages-2] || wide_err_s6) begin
                        clamped_q <= '0;
                    end else if (s16_pipe_q[p_stages-2]) begin
                        if (below_min)          clamped_q <= active_min[15:0];
                        else if (above_max)     clamped_q <= active_max[15:0];
                        else if (s16_below)     clamped_q <= -16'sd32768;
                        else if (s16_above)     clamped_q <= 16'sd32767;
                        else                    clamped_q <= rounded_q[15:0];
                    end else begin
                        if (below_min)          clamped_q <= {{8{active_min[7]}}, active_min[7:0]};
                        else if (above_max)     clamped_q <= {{8{active_max[7]}}, active_max[7:0]};
                        else if (s8_above)      clamped_q <= 16'sd127;
                        else if (s8_below)      clamped_q <= -16'sd128;
                        else                    clamped_q <= {{8{rounded_q[7]}}, rounded_q[7:0]};
                    end
                end
            end
            assign o_s8  = clamped_q[7:0];
            assign o_s16 = clamped_q;
        end else begin : g_dual_clamped_out
            logic signed [7:0]  s8_q;
            logic signed [15:0] s16_q;
            always_ff @(posedge clk) begin
                if (i_en) begin
                    lane_enable_q <= {lane_enable_q[p_stages-3:0], i_valid && i_lane_enable};
                    if (!lane_enable_q[p_stages-2] || wide_err_s6) begin
                        s8_q  <= '0;
                        s16_q <= '0;
                    end else begin
                        if (below_min)          s16_q <= active_min[15:0];
                        else if (above_max)     s16_q <= active_max[15:0];
                        else if (s16_below)     s16_q <= -16'sd32768;
                        else if (s16_above)     s16_q <= 16'sd32767;
                        else                    s16_q <= rounded_q[15:0];

                        if (below_min)          s8_q  <= active_min[7:0];
                        else if (above_max)     s8_q  <= active_max[7:0];
                        else if (s8_above)      s8_q  <= 8'sd127;
                        else if (s8_below)      s8_q  <= -8'sd128;
                        else                    s8_q  <= rounded_q[7:0];
                    end
                end
            end
            assign o_s8  = s8_q;
            assign o_s16 = s16_q;
        end
    endgenerate
endmodule

`default_nettype wire
