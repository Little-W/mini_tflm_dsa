// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Consolidated single-caller domain helper modules (8 modules).

// --- ia_ordered_coordinate_equal.sv ---
// 比较坐标加法结果的高位，结果保留 p_width 位。
module ia_ordered_coordinate_equal #(
    parameter int unsigned p_width = 32,
    parameter int unsigned p_low_width = 4
) (
    input  wire logic [p_width-1:0] i_a /* 待比较坐标加法的第一个操作数 */,
    input  wire logic [p_width-1:0] i_b /* 待比较坐标加法的第二个操作数 */,
    input  wire logic [p_width-p_low_width-1:0] i_target /* 坐标和去掉低位后的目标值 */,
    output logic o_equal /* 坐标和的高位与目标值相同 */
);
    logic [p_width-1:0] coord_sum;
    assign coord_sum = i_a + i_b;
    assign o_equal = (coord_sum[p_width-1:p_low_width] == i_target);
endmodule

// --- ia_ordered_coordinate_same.sv ---
// 比较两个共用偏移量的坐标和去掉低位后是否相同。
module ia_ordered_coordinate_same #(
    parameter int unsigned p_width = 32,
    parameter int unsigned p_low_width = 4,
    parameter bit p_preserve_increment_groups = 1'b1 // 保留参数接口兼容
) (
    input  wire logic [p_width-1:0] i_base_a /* 第一组坐标的基值 */,
    input  wire logic [p_width-1:0] i_base_b /* 第二组坐标的基值 */,
    input  wire logic [p_width-1:0] i_offset /* 两组坐标共用的偏移量 */,
    output logic o_equal /* 两个坐标和去掉低位后相同 */
);
    logic [p_width-1:0] sum_a, sum_b;
    assign sum_a = i_base_a + i_offset;
    assign sum_b = i_base_b + i_offset;
    assign o_equal = (sum_a[p_width-1:p_low_width] == sum_b[p_width-1:p_low_width]);
endmodule

// --- ia_ordered_coordinate_update.sv ---
// 比较配置接收前后的分块坐标。
module ia_ordered_coordinate_update #(
    parameter int unsigned p_width = 32,
    parameter int unsigned p_low_width = 4,
    parameter bit p_preserve_increment_groups = 1'b1 // 保留参数接口兼容
) (
    input  wire logic i_update, // 本周期接收新的坐标基值。
    input  wire logic [p_width-1:0] i_base, // 当前保存的坐标基值。
    input  wire logic [p_width-1:0] i_next_base, // 配置提供的新坐标基值。
    input  wire logic [p_width-1:0] i_offset, // 两个坐标共同使用的请求偏移量。
    output logic o_equal // 接收配置前后的坐标属于同一个分块。
);
    logic update_equal;

    ia_ordered_coordinate_same #(
        .p_width(p_width), .p_low_width(p_low_width),
        .p_preserve_increment_groups(p_preserve_increment_groups)
    ) u_updated_coordinate (
        .i_base_a(i_base), .i_base_b(i_next_base), .i_offset(i_offset),
        .o_equal(update_equal)
    );

    assign o_equal = !i_update || update_equal;
endmodule

// --- ia_burst_decrement.sv ---
// 将矩阵块每行拍数转换为八位突发长度减一字段。
module ia_burst_decrement #(
    parameter int unsigned p_width = 32
) (
    input wire logic [p_width-1:0] i_beats, // 当前行需要传输的数据拍数。
    output logic [7:0] o_length // 八位突发拍数减一字段。
);
    assign o_length = 8'(i_beats - p_width'(1));
endmodule

// --- ia_data_ready_select.sv ---
// 并行合并控制状态与发送活动，输出当周期可接受分组就绪条件的发送许可。
module ia_data_ready_select (
    input wire logic i_eligible, // 下一控制状态允许输入分组发送
    input wire logic i_clear_output, // 空闲或初始化状态清除输入发送状态
    input wire logic i_output_active, // 当前输入分组正在输出
    input wire logic i_send_trigger, // 本周期启动输入分组发送
    input wire logic i_current_valid, // 当前保存的输入数据有效标志
    input wire logic i_output_done, // 当前输入分组输出完成
    output logic o_data_valid // 下一周期控制状态及输出活动允许提供输入数据
);
    logic output_active_after;

    always_comb begin
        output_active_after = i_output_active;
        if (i_clear_output) begin
            output_active_after = 1'b0;
        end else if (i_send_trigger && i_current_valid) begin
            output_active_after = 1'b1;
        end else if (i_output_done) begin
            output_active_after = 1'b0;
        end
    end
    assign o_data_valid = i_eligible && !output_active_after;
endmodule

// --- ia_completion_select.sv ---
// 根据当周期装载完成和分组退休事件选择已并行计算的发送资格。
module ia_completion_select (
    input wire logic [1:0] i_events, // 高位为当前分组退休事件，低位为矩阵块装载完成事件
    input wire logic [3:0][1:0] i_ready, // 四种事件组合下的数据有效和分组发送就绪条件
    output logic [1:0] o_ready // 选定的数据有效标志和分组发送就绪标志
);
    assign o_ready = i_ready[i_events];
endmodule

// --- ia_ordered_coordinate.sv ---
module ia_ordered_coordinate #(
    parameter int unsigned p_width = 32,
    parameter int unsigned p_low_width = 4
) (
    input wire logic i_update,
    input wire logic [p_width-1:0] i_p_base, i_q_base,
    input wire logic [p_width-1:0] i_p_next_base, i_q_next_base,
    input wire logic [p_width-1:0] i_p_offset, i_q_offset,
    input wire logic [p_width-p_low_width-1:0] i_p_target,
    output logic o_p_match,
    output logic [1:0] o_update_match
);
    ia_ordered_coordinate_equal #(.p_width(p_width), .p_low_width(p_low_width)) u_p_match (
        .i_a(i_p_offset), .i_b(i_p_base), .i_target(i_p_target), .o_equal(o_p_match)
    );
    ia_ordered_coordinate_update #(.p_width(p_width), .p_low_width(p_low_width)) u_p_update (
        .i_update(i_update), .i_base(i_p_base), .i_next_base(i_p_next_base),
        .i_offset(i_p_offset), .o_equal(o_update_match[0])
    );
    ia_ordered_coordinate_update #(
        .p_width(p_width), .p_low_width(p_low_width), .p_preserve_increment_groups(1'b0)
    ) u_q_update (
        .i_update(i_update), .i_base(i_q_base), .i_next_base(i_q_next_base),
        .i_offset(i_q_offset), .o_equal(o_update_match[1])
    );
endmodule


// --- ia_address_add.sv ---
// 地址按定宽模加更新。
module ia_address_add #(
    parameter int unsigned p_width = 32
) (
    input wire logic [p_width-1:0] i_base /* 本次地址更新的基地址 */,
    input wire logic [p_width-1:0] i_step /* 本次地址更新的字节步长 */,
    output logic [p_width-1:0] o_address /* 基地址加步长后的定宽模地址 */
);
    assign o_address = i_base + i_step;
endmodule

`default_nettype wire
