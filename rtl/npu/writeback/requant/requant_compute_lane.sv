// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// =============================================================================
// 模块名: requant_compute_lane
// 功能说明:
//   NPU 重量化单通道计算流水线，统一支持 INT8、INT16 及 NMSIS 宽模式量化运算。
//   固定保持 7 个有效使能边沿 (REQUANT_LATENCY) 的输出延迟，确保与上层
//   vec_requant / shared_requant_manager 接口协议和数值精度完全一致。
// 关键流水结构:
//   - Stage 0~2: 乘积流水 (requant_shared_multiplier)，并行检查宽模式范围与移位错误。
//   - Stage 3~4: 粗/细两级右移与最近偶数舍入位生成 (requant_shift_pipeline)。
//   - Stage 5:   35 位商+零点偏移+舍入增量并行进位选择求和 (requant_round_add)。
//   - Stage 6:   35 位激活边界并行 3-bit 树形比较器 + INT8/INT16 饱和裁剪并寄存输出。
// =============================================================================
module requant_compute_lane #(
    // 1: 同步参数存储在数据接收后的下一个有效边沿提供乘数和移位量; 0: 同拍提供
    parameter bit p_delayed_parameters = 1'b0
) (
    input  wire logic               clk,                 // 工作时钟
    input  wire logic               rst_n,               // 异步低有效复位
    input  wire logic               i_en,                // 推进本通道量化流水寄存器的使能信号
    input  wire logic               i_clear,             // 同步清除当前量化流水有效状态
    input  wire logic               i_valid,             // 当前输入待量化累加结果有效标志
    input  wire logic               i_lane_enable,       // 当前通道参与本次量化运算的掩码使能
    input  wire logic signed [31:0] i_value,             // 待重新量化的 32 位有符号累加值
    input  wire logic               i_wide_mode         = 1'b0,   // 宽输入模式选择（1: NMSIS 64位累加值与Q15系数）
    input  wire logic signed [63:0] i_wide_value        = 64'sd0, // NMSIS 宽模式 64 位有符号累加值
    input  wire logic signed [6:0]  i_wide_shift        = 7'sd0,  // NMSIS 量化位移（用于范围合法性检查）
    input  wire logic signed [31:0] i_multiplier,                 // 本次量化使用的 32 位有符号乘数
    input  wire logic signed [31:0] i_factor_multiplier = 32'sd0, // 宽输入模式对应的 32 位有符号乘数
    input  wire logic [6:0]         i_amount,            // 乘积的总算术右移位数
    input  wire logic               i_s16,               // 当前结果选择 16 位输出格式标志
    input  wire logic signed [31:0] i_dst_offset,        // 舍入后加入的输出零点偏移
    input  wire logic signed [31:0] i_activation_min,    // 当前输出激活的最小允许值
    input  wire logic signed [31:0] i_activation_max,    // 当前输出激活的最大允许值
    output logic                    o_valid,             // 当前量化流水输出有效标志
    output logic                    o_wide_error,        // NMSIS 累加值、位移或限幅范围无效错误标志
    output logic signed [7:0]       o_s8,                // 裁剪后的 8 位有符号量化结果
    output logic signed [15:0]      o_s16                // 裁剪后的 16 位有符号量化结果
);
    //! 0. 算术与流水信号
    //! ------------------

    localparam int p_stages        = requant_pkg::REQUANT_LATENCY;
    localparam int p_amount_stages = p_delayed_parameters ? 2 : 3;

    logic               arithmetic_en;
    logic [p_stages-1:0] valid_q;
    logic [p_stages-2:0] lane_enable_q;
    logic [p_stages-1:0] wide_error_q;
    logic [p_stages-1:0] s16_mode_q;
    logic signed [31:0] offset_q [p_stages-2];
    logic signed [31:0] minimum_q [p_stages-1];
    logic signed [31:0] maximum_q [p_stages-1];
    logic [3:0]         range_equal;
    logic [3:0]         range_greater;
    logic [3:0]         range_equal_saved;
    logic [3:0]         range_greater_saved;
    logic               range_inputs_known;
    logic               range_known_saved;
    logic               wide_valid_saved;
    logic               wide_other_error_saved;
    logic               range_invalid_saved;
    logic [6:0]         amount_q [p_amount_stages];

    logic               product_i_en;
    logic signed [31:0] product_i_a;
    logic signed [31:0] product_i_b;
    logic signed [63:0] product_o_product;

    logic               shift_i_en;
    logic signed [63:0] shift_i_product;
    logic [6:0]         shift_i_amount;
    logic signed [33:0] shift_o_quotient;
    logic               shift_o_increment;

    logic               unused_round_carry;
    logic signed [34:0] rounded_q;
    logic signed [34:0] round_value;
    logic signed [34:0] offset_value;
    logic [1:0]         bound_less;
    logic               s16_below;
    logic               s16_above;
    logic               s8_below;
    logic               s8_above;

    //! 1. 接收数据与参数
    //! ------------------

    assign arithmetic_en = rst_n && i_en && !i_clear;
    assign o_valid       = valid_q[p_stages-1];
    assign o_wide_error  = wide_error_q[p_stages-1];

    // 激活范围按字节分组比较并在首级流水边界寄存。
    generate
        for (genvar group = 0; group < 4; group++) begin : g_input_range
            assign range_equal[group] = (i_activation_min[8*group +: 8] == i_activation_max[8*group +: 8]);
            if (group == 3) begin : g_signed
                assign range_greater[group] = $signed(i_activation_min[31:24]) > $signed(i_activation_max[31:24]);
            end else begin : g_unsigned
                assign range_greater[group] = i_activation_min[8*group +: 8] > i_activation_max[8*group +: 8];
            end
        end
    endgenerate

    always_comb begin
        range_inputs_known = 1'b1;
`ifndef SYNTHESIS
        range_inputs_known = 1'b0;
        case (^{i_activation_min, i_activation_max})
            1'b0, 1'b1: range_inputs_known = 1'b1;
            default: begin end
        endcase
`endif
    end

    assign range_invalid_saved = range_known_saved ?
        (range_greater_saved[3] ||
         (range_equal_saved[3] && range_greater_saved[2]) ||
         (range_equal_saved[3] && range_equal_saved[2] && range_greater_saved[1]) ||
         (range_equal_saved[3] && range_equal_saved[2] && range_equal_saved[1] && range_greater_saved[0])) :
        1'bx;

    assign product_i_en    = arithmetic_en;
    assign product_i_a     = i_value;
    assign product_i_b     = i_multiplier;
    assign shift_i_en      = arithmetic_en;
    assign shift_i_product = product_o_product;
    assign shift_i_amount  = amount_q[p_amount_stages-1];

    requant_shared_multiplier #(
        .p_delayed_parameters (p_delayed_parameters)
    ) u_product (
        .clk                 (clk),
        .i_en                (product_i_en),
        .i_wide_mode         (i_wide_mode),
        .i_value             (product_i_a),
        .i_wide_value        (i_wide_value),
        .i_multiplier        (product_i_b),
        .i_factor_multiplier (i_factor_multiplier),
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

    requant_shift_pipeline u_shift (
        .clk         (clk),
        .i_en        (shift_i_en),
        .i_product   (shift_i_product),
        .i_amount    (shift_i_amount),
        .o_quotient  (shift_o_quotient),
        .o_increment (shift_o_increment)
    );

    //! 2. 舍入并保存偏移结果
    //! ----------------------

    // 34 位商、32 位偏移和舍入增量的完整和使用 35 位有符号数保存。
    // INT16 的输出零点为零，偏移随流水保持与数据对应。
    assign offset_value = s16_mode_q[p_stages-3] ? 35'sd0 :
        {{3{offset_q[p_stages-3][31]}}, offset_q[p_stages-3]};

    requant_round_add u_round_offset (
        .i_a         ({shift_o_quotient[33], shift_o_quotient}),
        .i_b         (offset_value),
        .i_increment (shift_o_increment),
        .o_sum       (round_value)
    );
    assign unused_round_carry = 1'b0;

    always_ff @(posedge clk) begin
        if (arithmetic_en) begin
            rounded_q <= round_value;
        end
    end

    //! 3. 裁剪输出并传递有效位
    //! ------------------------

    // 翻转最高符号位转为 35 位无符号比较，采用 3-bit 分组 4 级 LUT 树结构（无长进位链）。
    generate
        for (genvar bound = 0; bound < 2; bound++) begin : g_bound
            logic [34:0] lhs;
            logic [34:0] rhs;
            logic [35:0] u_lhs;
            logic [35:0] u_rhs;
            (* keep = 1 *) logic [11:0] lt1;
            (* keep = 1 *) logic [11:0] eq1;
            (* keep = 1 *) logic [3:0]  lt2;
            (* keep = 1 *) logic [3:0]  eq2;
            logic        lt_lo;
            logic        tree_less;

            if (bound == 0) begin : g_minimum
                assign lhs = rounded_q;
                assign rhs = {{3{minimum_q[p_stages-2][31]}}, minimum_q[p_stages-2]};
            end else begin : g_maximum
                assign lhs = {{3{maximum_q[p_stages-2][31]}}, maximum_q[p_stages-2]};
                assign rhs = rounded_q;
            end

            assign u_lhs = {1'b0, ~lhs[34], lhs[33:0]};
            assign u_rhs = {1'b0, ~rhs[34], rhs[33:0]};

            for (genvar c = 0; c < 12; c++) begin : g_cmp3
                assign lt1[c] = (u_lhs[3*c +: 3] < u_rhs[3*c +: 3]);
                assign eq1[c] = (u_lhs[3*c +: 3] == u_rhs[3*c +: 3]);
            end

            for (genvar g = 0; g < 4; g++) begin : g_merge3
                assign lt2[g] = lt1[3*g+2] |
                                (eq1[3*g+2] & lt1[3*g+1]) |
                                (eq1[3*g+2] & eq1[3*g+1] & lt1[3*g]);
                assign eq2[g] = eq1[3*g+2] & eq1[3*g+1] & eq1[3*g];
            end

            assign lt_lo     = lt2[1] | (eq2[1] & lt2[0]);
            assign tree_less = lt2[3] | (eq2[3] & lt2[2]) | (eq2[3] & eq2[2] & lt_lo);

            always_comb begin
                bound_less[bound] = tree_less;
`ifndef SYNTHESIS
                case (^{lhs, rhs})
                    1'b0, 1'b1: bound_less[bound] = tree_less;
                    default:    bound_less[bound] = ($signed(lhs) < $signed(rhs));
                endcase
`endif
            end
        end
    endgenerate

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
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            valid_q                <= '0;
            lane_enable_q          <= '0;
            wide_error_q           <= '0;
            range_equal_saved      <= '0;
            range_greater_saved    <= '0;
            range_known_saved      <= 1'b1;
            wide_valid_saved       <= 1'b0;
            wide_other_error_saved <= 1'b0;
            s16_mode_q             <= '0;
            o_s8                   <= '0;
            o_s16                  <= '0;
        end else if (i_clear) begin
            valid_q                <= '0;
            lane_enable_q          <= '0;
            wide_error_q           <= '0;
            range_equal_saved      <= '0;
            range_greater_saved    <= '0;
            range_known_saved      <= 1'b1;
            wide_valid_saved       <= 1'b0;
            wide_other_error_saved <= 1'b0;
            s16_mode_q             <= '0;
            o_s8                   <= '0;
            o_s16                  <= '0;
        end else if (i_en) begin
            valid_q                <= {valid_q[p_stages-2:0], i_valid};
            lane_enable_q          <= {lane_enable_q[p_stages-3:0], i_valid && i_lane_enable};
            range_equal_saved      <= range_equal;
            range_greater_saved    <= range_greater;
            range_known_saved      <= range_inputs_known;
            wide_valid_saved       <= i_valid && i_wide_mode;
            wide_other_error_saved <= (i_wide_value[63:47] != {17{i_wide_value[47]}}) ||
                                      (i_wide_shift < -7'sd31) || (i_wide_shift > 7'sd7);
            wide_error_q           <= {wide_error_q[p_stages-2:1],
                                       wide_valid_saved && (wide_other_error_saved || range_invalid_saved),
                                       1'b0};
            s16_mode_q             <= {s16_mode_q[p_stages-2:0], i_s16};
            offset_q[0]            <= i_dst_offset;
            minimum_q[0]           <= i_activation_min;
            maximum_q[0]           <= i_activation_max;
            for (int stage = 1; stage < p_stages-2; stage++) begin
                offset_q[stage] <= offset_q[stage-1];
            end
            for (int stage = 1; stage < p_stages-1; stage++) begin
                minimum_q[stage] <= minimum_q[stage-1];
                maximum_q[stage] <= maximum_q[stage-1];
            end
            if (!lane_enable_q[p_stages-2] || wide_error_q[p_stages-2]) begin
                o_s8  <= '0;
                o_s16 <= '0;
            end else begin
                if (bound_less[0])       o_s16 <= minimum_q[p_stages-2][15:0];
                else if (bound_less[1])  o_s16 <= maximum_q[p_stages-2][15:0];
                else if (s16_below)      o_s16 <= -16'sd32768;
                else if (s16_above)      o_s16 <= 16'sd32767;
                else                     o_s16 <= rounded_q[15:0];

                if (bound_less[0])       o_s8  <= minimum_q[p_stages-2][7:0];
                else if (bound_less[1])  o_s8  <= maximum_q[p_stages-2][7:0];
                else if (s8_above)       o_s8  <= 8'sd127;
                else if (s8_below)       o_s8  <= -8'sd128;
                else                     o_s8  <= rounded_q[7:0];
            end
        end
    end
endmodule

`default_nettype wire
