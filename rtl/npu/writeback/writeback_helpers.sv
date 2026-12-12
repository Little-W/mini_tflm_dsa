// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Consolidated single-caller writeback/requant helper modules (4 modules).

// --- oa_writer_compare.sv ---
// 比较输出写回的索引与上界，使用原生无符号比较映射至 Xilinx CARRY4 进位链。
module oa_writer_compare #(
    parameter int unsigned p_width = 32
) (
    input  wire logic [p_width-1:0] i_value, // 待检查的索引或字节偏移。
    input  wire logic [p_width-1:0] i_limit, // 当前范围的排他上界。
    output logic                    o_less   // 输入值严格小于上界。
);
    assign o_less = (i_value < i_limit);
endmodule

// --- requant_group_difference.sv ---
// 计算完整行数与当前组起点之间的定宽差值及最高进位。
module requant_group_difference (
    input  wire logic [31:0] i_rows,          // 需要处理的完整行数
    input  wire logic [31:0] i_inverse_start, // 当前组起始行的按位取反值
    output logic      [31:0] o_difference,    // 完整行数减去当前组起始行的差值
    output logic             o_carry          // 最高位输出进位
);
    logic unused_lsb;
    assign {o_carry, o_difference, unused_lsb} =
        {1'b0, i_rows, 1'b1} + {1'b0, i_inverse_start, 1'b1};
endmodule

// --- requant_group_last.sv ---
// 根据当前行、末行及复用掩码生成最后一块和最后一组标志。
module requant_group_last #(
    parameter int unsigned p_tile_width = 16
) (
    input  wire logic [p_tile_width-1:0] i_row,        // 当前块的行坐标
    input  wire logic [p_tile_width-1:0] i_last_row,   // 最后一个块的行坐标
    input  wire logic [p_tile_width-1:0] i_mask,       // 当前复用组对应的低位掩码
    output logic                         o_last_tile,  // 当前块为完整行范围中的最后一个块
    output logic                         o_last_group  // 当前块位于复用组末端
);
    assign o_last_tile  = (i_row == i_last_row);
    assign o_last_group = o_last_tile || ((i_row & i_mask) == i_mask);
endmodule

// --- requant_round_add.sv ---
// =============================================================================
// 模块名: requant_round_add
// 功能说明:
//   计算量化商、输出零点偏移与 1 位舍入增量的完整定宽和 (i_a + i_b + i_increment)。
// 关键架构与面积优化:
//   - 使用原生定宽带进位加法映射至 Xilinx 7 系列 CARRY4 进位链（35 位仅 9 个 CARRY4），
//     在满足 150 MHz 时序的同时消除双份进位选择加法器与前缀选择逻辑。
// =============================================================================
module requant_round_add #(
    parameter int unsigned p_width     = 35  // 输入与输出数据位宽（默认 35 位）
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
