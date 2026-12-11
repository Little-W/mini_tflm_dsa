// SPDX-License-Identifier: Apache-2.0
`default_nettype none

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

`default_nettype wire
