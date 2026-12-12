// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Consolidated single-caller domain helper modules (8 modules).

// --- kernel_request_idle.sv ---
// 同周期请求参与空闲判断，开始事件和后台空闲条件并行计算。
module kernel_request_idle (
    input  wire logic i_request /* 当前客户端请求一次装载 */,
    input  wire logic i_granted /* 共享 DMA 已授予当前请求 */,
    input  wire logic i_quiescent /* 此前没有活动装载事务 */,
    output logic o_start /* 请求与授予同时成立的启动事件 */,
    output logic o_idle /* 当前没有活动事务且未接收新请求 */
);
    assign o_start = i_request && i_granted;
    assign o_idle = i_quiescent && !(i_request && i_granted);
endmodule

// --- kernel_candidate_equal.sv ---
// 比较两个定宽候选字段向量是否相等。
module kernel_candidate_equal #(
    parameter int p_width = 160
) (
    input  wire logic [p_width-1:0] i_current /* 当前候选字段向量 */,
    input  wire logic [p_width-1:0] i_saved /* 已保存候选字段向量 */,
    output logic o_equal /* 两组候选字段完全相等 */
);
    assign o_equal = (i_current == i_saved);
endmodule

// --- kernel_burst_encode.sv ---
// 输出 AXI 突发长度的低八位，独立完成列数与数据宽度的组合编码。
module kernel_burst_encode #(
    parameter int p_width = 32,
    parameter int p_size = 16,
    parameter int p_bus_width = 64
) (
    input  wire logic [p_width-1:0] i_columns /* 本次读取的有效元素列数 */,
    input  wire logic i_use16 /* 每个待读取元素占两个字节 */,
    input  wire logic i_tile_packed /* 使用固定宽度的连续分块读取 */,
    output logic [7:0] o_length_m1 /* 每行 AXI 传输拍数减一的8 位编码 */
);
    localparam int p_elements_s8 = p_bus_width / 8;
    localparam int p_elements_s16 = p_bus_width / 16;
    localparam int p_shift_s8 = $clog2(p_elements_s8);
    localparam int p_shift_s16 = $clog2(p_elements_s16);
    logic [p_width-1:0] packed_beats;
    logic [7:0] column_length_m1;

    assign packed_beats = p_width'(p_size/p_elements_s8) << (i_use16 ? 1 : 0);
    if (p_width >= 8+p_shift_s8 && p_elements_s8 > 0 && p_elements_s16 > 0 &&
        (p_elements_s8 & (p_elements_s8-1)) == 0 &&
        (p_elements_s16 & (p_elements_s16-1)) == 0) begin : g_count_encoding
        logic [p_width-1:0] columns_m1;
        assign columns_m1 = i_columns - 1'b1;
        assign column_length_m1 = i_use16 ?
            8'(columns_m1 >> p_shift_s16) : 8'(columns_m1 >> p_shift_s8);
    end else begin : g_narrow_width
        logic [p_width-1:0] beats;
        assign beats = i_use16 ?
            ((i_columns+p_width'(p_elements_s16-1)) >> p_shift_s16) :
            ((i_columns+p_width'(p_elements_s8-1)) >> p_shift_s8);
        assign column_length_m1 = 8'(beats-1);
    end
    assign o_length_m1 = i_tile_packed ? 8'(packed_beats-1) :
        ((i_columns == '0) ? 8'd0 : column_length_m1);
endmodule

// --- kernel_completion_check.sv ---
// 检查本周期发送结束后是否已经覆盖全部加载结果。
module kernel_completion_check (
    input wire logic [1:0] i_pending_loads, // 已发出而尚未完成加载的分块数量
    input wire logic [1:0] i_pending_sends, // 已发出而尚未完成发送的分块数量
    input wire logic i_issued_zero, // 完整发出计数为零
    input wire logic i_issued_one, // 完整发出计数为一
    input wire logic i_all_loads_done, // 先前周期已经完成全部加载
    input wire logic i_all_loads_issued, // 全部加载请求已经发出
    input wire logic i_load_done, // 本周期完成一个分块加载
    output logic o_complete // 本周期发送结束后已经覆盖全部加载结果
);
    logic [1:0] remaining_sends, remaining_loads;
    logic sends_wrap, loads_wrap, load_count_reached, covers;

    assign remaining_sends = i_pending_sends - 2'd1;
    assign sends_wrap = (remaining_sends != 2'd0 && i_issued_zero) ||
        (remaining_sends == 2'd2 && i_issued_one);
    assign load_count_reached = (i_pending_loads == 2'd1) || (i_pending_loads == 2'd2 && i_issued_zero);
    assign remaining_loads = i_pending_loads - 2'(i_load_done);
    assign loads_wrap = (remaining_loads != 2'd0 && i_issued_zero) ||
        (remaining_loads == 2'd2 && i_issued_one);
    assign covers = (sends_wrap != loads_wrap) ? sends_wrap : (remaining_sends <= remaining_loads);
    assign o_complete = (i_all_loads_done || (i_load_done && i_all_loads_issued && load_count_reached)) && covers;
endmodule

// --- kernel_count_increment.sv ---
// 计算定宽计数值加一后的结果。
module kernel_count_increment #(
    parameter int unsigned p_width = 29
) (
    input wire logic [p_width-1:0] i_value, // 当前计数值
    output logic [p_width-1:0] o_next // 加一后的计数值
);
    assign o_next = i_value + p_width'(1);
endmodule

// --- kernel_column_select4.sv ---
// 根据二位索引选择四组权重列数据中的一组。
module kernel_column_select4 #(
    parameter int unsigned p_width = 16
) (
    input wire logic [1:0] i_select, // 候选数据选择条件
    input wire logic [p_width-1:0] i_data0, // 索引为零的权重列数据
    input wire logic [p_width-1:0] i_data1, // 索引为一的权重列数据
    input wire logic [p_width-1:0] i_data2, // 索引为二的权重列数据
    input wire logic [p_width-1:0] i_data3, // 索引为三的权重列数据
    output logic [p_width-1:0] o_data // 选择后的输出数据
);
    assign o_data = i_select[1] ? (i_select[0] ? i_data3 : i_data2) :
        (i_select[0] ? i_data1 : i_data0);
endmodule

// --- kernel_group_step.sv ---
// 计算权重列组步长与复用次数的完整定宽乘积。
module kernel_group_step #(
    parameter int unsigned p_width = 32,
    parameter int unsigned p_count_width = 29
) (
    input wire logic [p_width-1:0] i_step, // 每个权重列组的地址步长
    input wire logic [p_count_width-1:0] i_reuse, // 权重列组复用次数
    output logic [p_width-1:0] o_product // 列组步长与复用次数之积
);
    logic [3:0] shift_amount;
    logic select_twenty_five;
    logic [p_width-1:0] shifted_product, product_twenty_five;

    always_comb begin
        shift_amount = '0;
        select_twenty_five = 1'b0;
        case (i_reuse)
            p_count_width'(2):    shift_amount = 4'd1;
            p_count_width'(4):    shift_amount = 4'd2;
            p_count_width'(8):    shift_amount = 4'd3;
            p_count_width'(16):   shift_amount = 4'd4;
            p_count_width'(25):   select_twenty_five = 1'b1;
            p_count_width'(32):   shift_amount = 4'd5;
            p_count_width'(64):   shift_amount = 4'd6;
            p_count_width'(128):  shift_amount = 4'd7;
            p_count_width'(256):  shift_amount = 4'd8;
            p_count_width'(512):  shift_amount = 4'd9;
            p_count_width'(1024): shift_amount = 4'd10;
            default: ;
        endcase
    end

    assign shifted_product = i_step << shift_amount;
    assign product_twenty_five = (i_step << 4) + (i_step << 3) + i_step;
    assign o_product = select_twenty_five ? product_twenty_five : shifted_product;
endmodule

// --- kernel_traversal_count.sv ---
// 计算遍历列位置递增及分组、重复计数器的末端检测。
module kernel_traversal_count #(
    parameter int unsigned p_width = 29
) (
    input wire logic [p_width-1:0] i_column, // 当前列位置
    output logic [p_width-1:0] o_column_next, // 下一列位置
    input wire logic [p_width-1:0] i_group, // 当前列组索引
    input wire logic [p_width-1:0] i_group_limit, // 列组总数
    output logic o_group_last, // 当前是否为最后一个列组
    input wire logic [p_width-1:0] i_repeat, // 当前重复索引
    input wire logic [p_width-1:0] i_repeat_limit, // 重复总次数
    output logic o_repeat_last // 当前是否为最后一次重复
);
    assign o_column_next = i_column + p_width'(1);
    assign o_group_last  = (i_group >= i_group_limit) || ((i_group + p_width'(1)) == i_group_limit);
    assign o_repeat_last = (i_repeat >= i_repeat_limit) || ((i_repeat + p_width'(1)) == i_repeat_limit);
endmodule

`default_nettype wire
