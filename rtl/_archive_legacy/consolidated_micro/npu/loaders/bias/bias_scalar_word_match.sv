// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 比较标量偏置模地址所在的数据字与写入字地址。
module bias_scalar_word_match #(
    parameter int unsigned p_sum_width = 9,
    parameter int unsigned p_address_width = 8,
    parameter int unsigned p_words_per_read = 2
) (
    input wire logic [p_sum_width-1:0] i_base, // 已保存偏置分组的标量元素基址。
    input wire logic [p_sum_width-1:0] i_index, // 分组内的标量元素索引。
    input wire logic [p_address_width-1:0] i_word_address, // 待比较的物理写入字地址。
    output logic o_equal // 模加结果所在的物理数据字与写入地址相同。
);
    logic [p_sum_width-1:0] scalar_sum;
    assign scalar_sum = i_base + i_index;
    if (p_words_per_read > 0 && (p_words_per_read & (p_words_per_read - 1)) == 0) begin : g_pow2
        localparam int unsigned p_shift = $clog2(p_words_per_read);
        assign o_equal = (p_address_width'(scalar_sum >> p_shift) == i_word_address);
    end else begin : g_general
        assign o_equal = (p_address_width'(scalar_sum / p_words_per_read) == i_word_address);
    end
endmodule

`default_nettype wire
