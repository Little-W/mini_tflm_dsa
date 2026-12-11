// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 计算量化参数装载位置与本次增量之和。
module requant_load_advance (
    input  wire logic [31:0] i_offset,    // 当前组内或装载偏移
    input  wire logic [31:0] i_increment, // 本次装载推进的元素数量
    output logic      [31:0] o_offset     // 推进后的装载偏移
);
    assign o_offset = i_offset + i_increment;
endmodule

`default_nettype wire
