// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// =============================================================================
// 模块名: requant_shift_pipeline
// 功能说明:
//   两级有符号算术右移流水线，将 64 位有符号乘积按总右移量移位，保留 34 位
//   有符号商以及保护位与粘滞位（舍弃位或值），支持向最近偶数舍入与饱和限幅。
// 关键流水与设计说明:
//   - 第 1 级（粗移位）: 按 i_amount[5:3] 通过单级 8:1 选择器与字节级粘滞掩码完成
//     0..56 位粗右移，并并行完成高段溢出检测。
//   - 第 2 级（细移位）: 按寄存后的 fine_amount_q 通过单级 8:1 选择器完成 0..7 位
//     细右移、溢出饱和与最近偶数进位判断，寄存输出商和舍入加一标志。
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

    logic [6:0]         coarse_byte_nz;
    logic signed [42:0] coarse_next;
    logic signed [42:0] coarse_q;
    logic [2:0]         fine_amount_q;
    logic               coarse_overflow_q;
    logic               sign_q;
    logic               zero_q;
    logic [35:0]        fine_shifted;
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

    // 预计算 7 段舍弃字节的非零标志，单级 8:1 选择器直接生成 43 位粗移位结果与粘滞位。
    assign coarse_byte_nz[0] = |i_product[6:0];
    assign coarse_byte_nz[1] = |i_product[14:7];
    assign coarse_byte_nz[2] = |i_product[22:15];
    assign coarse_byte_nz[3] = |i_product[30:23];
    assign coarse_byte_nz[4] = |i_product[38:31];
    assign coarse_byte_nz[5] = |i_product[46:39];
    assign coarse_byte_nz[6] = |i_product[54:47];

    always_comb begin
        unique case (i_amount[5:3])
            3'd0: coarse_next = $signed({i_product[40:0], 2'b00});
            3'd1: coarse_next = $signed({i_product[48:7], coarse_byte_nz[0]});
            3'd2: coarse_next = $signed({i_product[56:15], |coarse_byte_nz[1:0]});
            3'd3: coarse_next = $signed({i_product[63], i_product[63:23], |coarse_byte_nz[2:0]});
            3'd4: coarse_next = $signed({{9{i_product[63]}}, i_product[63:31], |coarse_byte_nz[3:0]});
            3'd5: coarse_next = $signed({{17{i_product[63]}}, i_product[63:39], |coarse_byte_nz[4:0]});
            3'd6: coarse_next = $signed({{25{i_product[63]}}, i_product[63:47], |coarse_byte_nz[5:0]});
            3'd7: coarse_next = $signed({{33{i_product[63]}}, i_product[63:55], |coarse_byte_nz[6:0]});
            default: coarse_next = '0;
        endcase
    end

    // 粗移位的溢出只检查仍可能超出保留范围的三个原始高段。
    always_comb begin
        coarse_overflow_fast = 1'b0;
        case (i_amount[5:3])
            3'd0: coarse_overflow_fast = i_product[63:40] != {24{i_product[40]}};
            3'd1: coarse_overflow_fast = i_product[63:48] != {16{i_product[48]}};
            3'd2: coarse_overflow_fast = i_product[63:56] != {8{i_product[56]}};
            default: begin end
        endcase
        coarse_overflow = coarse_overflow_fast;
    end

    always_ff @(posedge clk) begin
        if (i_en) begin
            coarse_q          <= coarse_next;
            coarse_overflow_q <= coarse_overflow;
            fine_amount_q     <= i_amount[2:0];
            sign_q            <= i_product[63];
            zero_q            <= i_amount[6];
        end
    end

    //! 2. 保存细移位与舍入结果
    //! ------------------------

    // 剩余移位最多七位，单级 8:1 选择器直接生成最终 34 位商、保护位与粘滞位。
    always_comb begin
        unique case (fine_amount_q)
            3'd0: fine_shifted = coarse_q[35:0];
            3'd1: fine_shifted = {coarse_q[36:2], |coarse_q[1:0]};
            3'd2: fine_shifted = {coarse_q[37:3], |coarse_q[2:0]};
            3'd3: fine_shifted = {coarse_q[38:4], |coarse_q[3:0]};
            3'd4: fine_shifted = {coarse_q[39:5], |coarse_q[4:0]};
            3'd5: fine_shifted = {coarse_q[40:6], |coarse_q[5:0]};
            3'd6: fine_shifted = {coarse_q[41:7], |coarse_q[6:0]};
            3'd7: fine_shifted = {coarse_q[42:8], |coarse_q[7:0]};
            default: fine_shifted = '0;
        endcase
    end

    // 符号扩展检查直接读取已寄存高位，各位是否保留由细移位量并行决定。
    assign fine_difference = coarse_q[41:35] ^ {7{coarse_q[42]}};
    for (genvar bit_index = 0; bit_index < 7; bit_index++) begin : g_fine_overflow
        assign fine_overflow_terms[bit_index] = fine_difference[bit_index] &&
            (fine_amount_q <= 3'(bit_index));
    end
    assign fine_overflow_fast = |fine_overflow_terms;

    assign fine_overflow = coarse_overflow_q || fine_overflow_fast;

    always_comb begin
        bounded_quotient = $signed(fine_shifted[35:2]);
        if (zero_q) begin
            bounded_quotient = '0;
        end else if (fine_overflow) begin
            bounded_quotient = sign_q ? 34'sh200000000 : 34'sh1ffffffff;
        end
    end

    logic fine_increment;
    generate
        if (p_enable_scalar_sr) begin : g_scalar_sr
            logic [14:0] sr_win15;
            logic [7:0]  sr_frac8_comb;
            logic [7:0]  sr_frac8_q;
            logic        sr_en_q;

            // 先按粗移位选出 15-bit 窗口再执行 8-bit 细移位，替代 32-bit 桶形移位器。
            always_comb begin
                unique case (i_amount[5:3])
                    3'd1:    sr_win15 = i_product[14:0];
                    3'd2:    sr_win15 = i_product[22:8];
                    3'd3:    sr_win15 = i_product[30:16];
                    3'd4:    sr_win15 = {7'd0, i_product[31:24]};
                    default: sr_win15 = 15'd0;
                endcase
                sr_frac8_comb = sr_win15[i_amount[2:0] +: 8];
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
                (!zero_q && fine_shifted[1] && (fine_shifted[0] || fine_shifted[2]));
            
        end else begin : g_no_scalar_sr
            assign fine_increment = !zero_q && fine_shifted[1] && (fine_shifted[0] || fine_shifted[2]);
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
