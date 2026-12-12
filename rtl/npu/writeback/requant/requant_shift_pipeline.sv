// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// =============================================================================
// 模块名: requant_shift_pipeline
// 功能说明:
//   两级有符号算术右移流水线，将 64 位有符号乘积按总右移量移位，保留 34 位
//   有符号商以及保护位与粘滞位（舍弃位或值），支持向最近偶数舍入与饱和限幅。
// 关键流水与设计说明:
//   - 第 1 级（粗移位）: 按 i_amount[5:3] 依次完成 32/16/8 位算术右移与溢出检测，
//     采用独立阶段信号消除非压缩数组自依赖警告。
//   - 第 2 级（细移位）: 按寄存后的 fine_amount_q 完成 4/2/1 位算术右移、溢出饱和
//     与最近偶数进位判断，寄存输出商和舍入加一标志。
// =============================================================================
module requant_shift_pipeline #(
    parameter bit p_enable_scalar_sr = 1'b0      // 1: 启用 ORCA-QZO 8-bit 随机舍入钩子 (仅 Lane 0)
) (
    input  wire logic               clk,         // 工作时钟
    input  wire logic               i_en,        // 流水线推进使能（高有效）
    input  wire logic signed [63:0] i_product,   // 待舍入的 64 位有符号乘积
    input  wire logic [6:0]         i_amount,    // 乘积的总算术右移位数（最高位为清零标志）
    input  wire logic               i_sr_en = 1'b0,       // 8 位随机舍入使能
    input  wire logic [7:0]         i_sr_rand8 = 8'd0,    // 8 位 LFSR 均匀随机阈值
    output wire logic signed      [33:0] o_quotient,  // 右移后保留的 34 位有符号商
    output wire logic                    o_increment, // 按最近偶数舍入规则需要加一标志
    output wire logic signed      [33:0] o_comb_quotient,  // 第 2 级细移位组合商（供标量旁路提早一拍采样）
    output wire logic                    o_comb_increment  // 第 2 级细移位组合舍入增量
);
    //! 0. 移位与舍入信号
    //! ------------------

    logic signed [65:0] coarse_s0;
    logic signed [65:0] coarse_s1;
    logic signed [65:0] coarse_s2;
    logic signed [65:0] coarse_s3;
    logic signed [42:0] coarse_q;
    logic [2:0]         fine_amount_q;
    logic               coarse_overflow_q;
    logic               sign_q;
    logic               zero_q;
    logic signed [42:0] fine_s0;
    logic signed [42:0] fine_s1;
    logic signed [42:0] fine_s2;
    logic signed [42:0] fine_s3;
    logic               fine_overflow;
    logic               coarse_overflow;
    logic               coarse_overflow_fast;
    logic               fine_overflow_fast;
    logic [6:0]         fine_difference;
    logic [6:0]         fine_overflow_terms;
    logic signed [33:0] bounded_quotient;
    logic signed [33:0] quotient_q;
    logic               increment_q;

    //! 1. 保存粗移位结果
    //! ------------------

    // 低两位依次保存保护位与全部已舍弃位的或值。
    assign coarse_s0 = {i_product, 2'b00};
    assign coarse_s1 = i_amount[5] ?
        {{32{coarse_s0[65]}}, coarse_s0[65:33], (|coarse_s0[32:0])} : coarse_s0;
    assign coarse_s2 = i_amount[4] ?
        {{16{coarse_s1[65]}}, coarse_s1[65:17], (|coarse_s1[16:0])} : coarse_s1;
    assign coarse_s3 = i_amount[3] ?
        {{8{coarse_s2[65]}},  coarse_s2[65:9],  (|coarse_s2[8:0])}  : coarse_s2;

    // 粗移位的溢出只检查仍可能超出保留范围的三个原始高段。
    always_comb begin
        coarse_overflow_fast = 1'b0;
        case (i_amount[5:3])
            3'd0: coarse_overflow_fast = i_product[63:40] != {24{i_product[40]}};
            3'd1: coarse_overflow_fast = i_product[63:48] != {16{i_product[48]}};
            3'd2: coarse_overflow_fast = i_product[63:56] != {8{i_product[56]}};
            default: begin end
        endcase
        coarse_overflow = coarse_s3[65:42] != {24{coarse_s3[42]}};
        case (^{i_product, i_amount[5:3]})
            1'b0, 1'b1: coarse_overflow = coarse_overflow_fast;
            default: begin end
        endcase
    end

    always_ff @(posedge clk) begin
        if (i_en) begin
            coarse_q          <= coarse_s3[42:0];
            coarse_overflow_q <= coarse_overflow;
            fine_amount_q     <= i_amount[2:0];
            sign_q            <= i_product[63];
            zero_q            <= i_amount[6];
        end
    end

    //! 2. 保存细移位与舍入结果
    //! ------------------------

    // 剩余移位最多七位，四十三位中间值保留最终商的全部有效位。
    assign fine_s0 = coarse_q;
    assign fine_s1 = fine_amount_q[2] ?
        {{4{fine_s0[42]}}, fine_s0[42:5], (|fine_s0[4:0])} : fine_s0;
    assign fine_s2 = fine_amount_q[1] ?
        {{2{fine_s1[42]}}, fine_s1[42:3], (|fine_s1[2:0])} : fine_s1;
    assign fine_s3 = fine_amount_q[0] ?
        {{1{fine_s2[42]}}, fine_s2[42:2], (|fine_s2[1:0])} : fine_s2;

    // 符号扩展检查直接读取已寄存高位，各位是否保留由细移位量并行决定。
    assign fine_difference = coarse_q[41:35] ^ {7{coarse_q[42]}};
    for (genvar bit_index = 0; bit_index < 7; bit_index++) begin : g_fine_overflow
        assign fine_overflow_terms[bit_index] = fine_difference[bit_index] &&
            (fine_amount_q <= 3'(bit_index));
    end
    assign fine_overflow_fast = |fine_overflow_terms;

    always_comb begin
        fine_overflow = coarse_overflow_q ||
            (fine_s3[42:35] != {8{fine_s3[35]}});
        case (^{coarse_q, fine_amount_q})
            1'b0, 1'b1: fine_overflow = coarse_overflow_q || fine_overflow_fast;
            default: begin end
        endcase
    end

    always_comb begin
        bounded_quotient = $signed(fine_s3[35:2]);
        if (zero_q) begin
            bounded_quotient = '0;
        end else if (fine_overflow) begin
            bounded_quotient = sign_q ? 34'sh200000000 : 34'sh1ffffffff;
        end
    end

    logic fine_increment;
    generate
        if (p_enable_scalar_sr) begin : g_scalar_sr
            logic [31:0] sr_shifted_low;
            logic [7:0]  sr_frac8_comb;
            logic [7:0]  sr_frac8_q;
            logic        sr_en_q;

            assign sr_shifted_low = i_product[31:0] >> i_amount[2:0];
            always_comb begin
                unique case (i_amount[5:3])
                    3'd1:    sr_frac8_comb = sr_shifted_low[7:0];
                    3'd2:    sr_frac8_comb = sr_shifted_low[15:8];
                    3'd3:    sr_frac8_comb = sr_shifted_low[23:16];
                    3'd4:    sr_frac8_comb = sr_shifted_low[31:24];
                    default: sr_frac8_comb = 8'd0;
                endcase
            end

            always_ff @(posedge clk) begin
                if (i_en) begin
                    sr_en_q <= i_sr_en;
                    if (i_sr_en) begin
                        sr_frac8_q <= sr_frac8_comb;
                    end
                end
            end

            assign fine_increment = sr_en_q ?
                (sr_frac8_q > i_sr_rand8) :
                (!zero_q && fine_s3[1] && (fine_s3[0] || fine_s3[2]));
            
        end else begin : g_no_scalar_sr
            assign fine_increment = !zero_q && fine_s3[1] && (fine_s3[0] || fine_s3[2]);
            wire logic _unused_sr_inputs = &{1'b0, i_sr_en, i_sr_rand8};
        end
    endgenerate

    assign o_comb_quotient  = bounded_quotient;
    assign o_comb_increment = fine_increment;

    always_ff @(posedge clk) begin
        if (i_en) begin
            quotient_q  <= bounded_quotient;
            increment_q <= fine_increment;
        end
    end
    assign o_quotient  = quotient_q;
    assign o_increment = increment_q;
endmodule

`default_nettype wire
