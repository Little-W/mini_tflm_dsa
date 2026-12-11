// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 计算完整行数与当前组起点之间的定宽差值及最高进位。
module requant_group_difference #(
    parameter bit p_keep_carry = 1'b1 // 兼容保留参数
) (
    input  wire logic [31:0] i_rows,          // 需要处理的完整行数
    input  wire logic [31:0] i_inverse_start, // 当前组起始行的按位取反值
    output logic      [31:0] o_difference,    // 完整行数减去当前组起始行的差值
    output logic             o_carry          // 最高位输出进位
);
    logic unused_lsb;
    assign {o_carry, o_difference, unused_lsb} =
        {1'b0, i_rows, 1'b1} + {1'b0, i_inverse_start, 1'b1};
endmodule

`default_nettype wire
