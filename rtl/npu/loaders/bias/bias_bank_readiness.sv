// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 并行检查两个偏置存储体的缓存块，形成读取资格。
module bias_bank_readiness #(
    parameter int unsigned p_block_width = 5
) (
    input wire logic [1:0][p_block_width-1:0] i_bank_block, // 两个偏置存储体的起始块索引。
    input wire logic [p_block_width-1:0] i_current_block, // 当前执行分组的起始块索引。
    input wire logic [p_block_width-1:0] i_cache_block, // 向量缓存内偏置块相对存储体的索引。
    input wire logic [1:0] i_resident, // 两个存储体分别覆盖当前请求范围。
    input wire logic i_cache_valid, // 向量缓存已保存完整偏置数据。
    input wire logic i_cache_bank, // 向量缓存数据所属的存储体。
    input wire logic i_active_bank, // 当前执行选择的偏置存储体。
    input wire logic i_is_mode, // 当前采用输入驻留模式的标量读取。
    output logic o_cache_hit, // 当前执行存储体的向量缓存命中。
    output logic o_bias_valid // 当前执行所需偏置已经准备完成。
);
    logic block_equal;
    assign block_equal = ((i_cache_block + i_bank_block[i_active_bank]) == i_current_block);
    assign o_cache_hit = i_cache_valid && (i_cache_bank == i_active_bank) && block_equal;
    assign o_bias_valid = i_resident[i_active_bank] && (i_is_mode || o_cache_hit);
endmodule

`default_nettype wire
