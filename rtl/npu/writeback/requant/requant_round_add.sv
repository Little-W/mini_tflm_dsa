// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// =============================================================================
// 模块名: requant_round_add
// 功能说明:
//   计算量化商、输出零点偏移与 1 位舍入增量的完整定宽和 (i_a + i_b + i_increment)。
// 关键架构与面积优化:
//   - 使用原生定宽带进位加法映射至 Xilinx 7 系列 CARRY4 进位链（35 位仅 9 个 CARRY4），
//     在满足 150 MHz 时序的同时消除双份进位选择加法器与前缀选择逻辑。
// =============================================================================
module requant_round_add #(
    parameter int unsigned p_width     = 35, // 输入与输出数据位宽（默认 35 位）
    parameter int unsigned p_low_width = 18  // 兼容保留参数（不改变外部例化接口）
) (
    input  wire logic [p_width-1:0] i_a,         // 量化商的完整有符号扩展位值
    input  wire logic [p_width-1:0] i_b,         // 输出零点偏移的完整有符号扩展位值
    input  wire logic               i_increment, // 当前舍入要求加入的 1 位增量
    output logic      [p_width-1:0] o_sum        // 包含舍入增量的完整定宽加法结果
);
    logic unused_co;
    logic unused_lsb;

    assign {unused_co, o_sum, unused_lsb} =
        {1'b0, i_a, i_increment} + {1'b0, i_b, i_increment};
endmodule

`default_nettype wire
