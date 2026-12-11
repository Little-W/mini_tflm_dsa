// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 根据参数写入索引、并行存储组数量和装载上限确定最后一次写入。
module requant_parameter_last #(
    parameter int unsigned p_index_width = 9,
    parameter int unsigned p_banks       = 2,
    parameter int unsigned p_word        = 0
) (
    input  wire logic [p_index_width-1:0] i_index, // 当前参数写入索引
    input  wire logic [31:0]              i_limit, // 完整参数装载数量上限
    output logic                          o_last   // 本次写入完成全部参数装载
);
    wire [p_index_width-1:0] word_index = i_index + p_index_width'(p_word);

    assign o_last = ({1'b0, 32'(word_index)} + 33'(p_banks)) >= {1'b0, i_limit};
endmodule

`default_nettype wire
