// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Consolidated single-caller domain helper modules (6 modules).

// --- bias_bank_readiness.sv ---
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

// --- bias_scalar_word_match.sv ---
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

// --- bias_read_enable_select.sv ---
// 合并偏置同步读取资格与同址写入条件。
module bias_read_enable_select (
    input wire logic i_enable, // 当前周期请求同步读取偏置数据。
    input wire logic i_write, // 当前周期存在实际被接受的存储写入。
    input wire logic i_scalar_next, // 当前读取采用已保存分组的后续标量地址。
    input wire logic i_scalar_collision, // 后续标量字地址与写入地址相同。
    input wire logic i_other_collision, // 其他已选读取分支与写入地址相同。
    output logic o_enable // 同拍碰撞检查后允许实际执行读取。
);
    assign o_enable = i_enable &&
        !(i_write && (i_other_collision || (i_scalar_next && i_scalar_collision)));
endmodule

// --- bias_resident_qualify.sv ---
// 结合驻留装载状态、清除条件及范围比较生成偏置请求命中资格。
module bias_resident_qualify (
    input  wire logic i_clear, // 清除当前驻留数据有效状态
    input  wire logic i_loaded, // 当前驻留数据已装载完成
    input  wire logic i_below_start, // 请求起点低于驻留范围起点
    input  wire logic i_above_end, // 请求末端高于驻留范围终点
    output logic o_valid // 当前比较对象有效
);
    assign o_valid = !i_clear && i_loaded && !i_below_start && !i_above_end;
endmodule

// --- npu_output_bias_mask.sv ---
// 为偏置通道边界形成低位掩码，并检查目标值是否为零。
module npu_output_bias_mask #(
    parameter int unsigned p_width = 10
) (
    input wire logic [p_width-1:0] i_target, // 需要比较的目标值
    output logic [p_width-1:0] o_mask, // 目标边界对应的连续低位掩码
    output logic o_zero // 目标边界为零
);
    logic [p_width-1:0] decremented;
    // 每一位直接读取低位全零条件，各位借位并行形成。
    for (genvar bit_index=0; bit_index<p_width; bit_index++) begin : g_decrement
        if (bit_index == 0) begin : g_first
            assign decremented[bit_index] = ~i_target[bit_index];
        end else begin : g_later
            assign decremented[bit_index] = i_target[bit_index] ^ (~|i_target[bit_index-1:0]);
        end
    end
    always_comb begin
        case (^i_target)
            1'b0, 1'b1: o_mask = decremented;
            default: o_mask = i_target - p_width'(1);
        endcase
    end
    assign o_zero = i_target == '0;
endmodule

// --- npu_output_bias_row_select.sv ---
// 在行索引更新末端选择组首清零，较晚到达的启动资格仅通过最终选择级。
module npu_output_bias_row_select #(
    parameter int unsigned p_width = 9
) (
    input wire logic [p_width-1:0] i_step, // 已完成保持、递增和行尾回绕选择的索引。
    input wire logic i_init, // 当前周期初始化偏置分组。
    input wire logic i_mode, // 当前任务使用输入驻留计算模式。
    input wire logic i_start, // 当前周期触发下一输入组。
    input wire logic i_sleep, // 偏置组处于暂停状态。
    output logic [p_width-1:0] o_next // 下一周期使用的偏置行索引。
);
    assign o_next = (i_init || (i_mode && i_start && !i_sleep)) ? '0 : i_step;
endmodule

`default_nettype wire
