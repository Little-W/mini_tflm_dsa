// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Consolidated single-caller domain helper modules (4 modules).

// --- npu_bias_channel_match.sv ---
// 按相邻位进位关系检查偏置通道，并在最终分组归并时形成带发送资格的结果。
// 普通比较与限定比较共用各组结果，保持定宽加一的完整模运算语义。
module npu_bias_channel_match #(
    parameter int unsigned p_width = 30
) (
    input wire logic [p_width-1:0] i_a, // 偏置基址字序号的按位反码
    input wire logic [p_width-1:0] i_target, // 当前数据流对应的通道序号
    input wire logic i_eligible, // 数据、部分和、控制状态和输出空间满足发送条件
    input wire logic i_mode_eligible, // 当前数据流及地址低位允许采用本通道比较
    output logic o_equal, // 通道序号等于输入值加一的定宽结果
    output logic o_qualified // 通道比较相等且发送资格有效
);
    localparam int unsigned p_pairs = (p_width + 1) / 2;
    localparam int unsigned p_groups = (p_pairs + 5) / 6;
    (* keep = 1 *) logic [p_pairs-1:0] pair_equal;
    (* keep = 1 *) logic [p_groups-1:0] group_equal;

    for (genvar pair = 0; pair < p_pairs; pair++) begin : g_pair
        localparam int unsigned p_count = p_width - 2 * pair < 2 ? 1 : 2;
        logic [2:0] a_pair, target_pair;
        for (genvar item = 0; item < 3; item++) begin : g_item
            localparam int p_bit = 2 * pair + item - 1;
            if (p_bit >= 0 && p_bit < p_width) begin : g_present
                assign a_pair[item] = i_a[p_bit];
                assign target_pair[item] = i_target[p_bit];
            end else begin : g_unused
                assign a_pair[item] = 1'b0;
                assign target_pair[item] = 1'b0;
            end
        end
        increment_equal_pair #(.p_first(pair == 0), .p_count(p_count)) u_pair (
            .i_a(a_pair), .i_target(target_pair), .o_equal(pair_equal[pair])
        );
    end
    for (genvar group = 0; group < p_groups; group++) begin : g_group
        localparam int unsigned p_first = 6 * group;
        localparam int unsigned p_count = p_pairs - p_first < 6 ? p_pairs - p_first : 6;
        assign group_equal[group] = &pair_equal[p_first +: p_count];
    end
    assign o_equal = &group_equal;
    npu_bias_issue_reduce #(.p_groups(p_groups)) u_issue (
        .i_group_equal(group_equal), .i_eligible(i_eligible),
        .i_mode_eligible(i_mode_eligible), .o_qualified(o_qualified)
    );
endmodule

// --- npu_bias_issue_optional.sv ---
// 直接归并六项输入条件，在当前步骤不需要读取偏置时形成完整发送候选。
// 帧位置和基址零值分别输入，允许各自与数据、控制准备过程并行完成。
module npu_bias_issue_optional (
    input wire logic i_eligible, // 数据、部分和、状态和输出空间允许发送
    input wire logic i_frame_mode, // 当前采用帧执行模式
    input wire logic i_base_nonzero, // 完整配置位宽内的偏置基址非零
    input wire logic i_frame_phase, // 当前数据流和帧位置要求读取偏置
    input wire logic i_visible_base_nonzero, // 直接执行时控制器可见的偏置基址非零
    input wire logic i_bias_available, // 已有偏置数据或当前计算无需重新读取偏置
    output logic o_qualified // 当前输入发送不需要等待通道地址检查
);
    assign o_qualified = i_eligible && (i_bias_available ||
        (i_frame_mode ? !(i_base_nonzero && i_frame_phase) : !i_visible_base_nonzero));
endmodule

// --- npu_bias_issue_reduce.sv ---
// 在比较分组的末级同时合并输入发送和数据流资格，保持各条件的并行路径。
module npu_bias_issue_reduce #(
    parameter int unsigned p_groups = 3
) (
    input wire logic [p_groups-1:0] i_group_equal, // 各相邻位比较分组均满足定宽加一关系
    input wire logic i_eligible, // 输入数据和计算控制已经允许发送
    input wire logic i_mode_eligible, // 本数据流与地址低位检查通过
    output logic o_qualified // 本通道地址为零且全部发送资格有效
);
    assign o_qualified = (&i_group_equal) && i_eligible && i_mode_eligible;
endmodule

// --- npu_bias_issue_select.sv ---
// 在一个末级选择中合并三个偏置候选和当前任务的完成状态。
// 帧模式使用提前准备的帧内状态，直接执行模式使用输出完成信号。
module npu_bias_issue_select #(
    parameter bit p_late_output_capacity = 1'b0
) (
    input wire logic [2:0] i_candidates, // 可直接发送及两种数据流的零地址发送候选
    input wire logic i_frame_mode, // 当前任务采用帧执行模式
    input wire logic i_frame_incomplete, // 当前帧尚未完成计算、部分和或输出处理
    input wire logic i_output_complete, // 直接执行任务的输出已经结束
    input wire logic [1:0] i_output_blocked = 2'b0, // 两种输出格式各自的容量阻塞条件
    output logic o_issue // 本周期触发输入数据发送
);
    if (p_late_output_capacity) begin : g_late_capacity
        logic task_pending;
        // 完成条件与容量判断并行准备，三个候选及两种格式的阻塞在末级合并。
        assign task_pending = i_frame_mode ? i_frame_incomplete : !i_output_complete;
        assign o_issue = (|i_candidates) && task_pending &&
            !i_output_blocked[0] && !i_output_blocked[1];
    end else begin : g_complete
        assign o_issue = (|i_candidates) && (i_frame_mode ? i_frame_incomplete : !i_output_complete);
    end
endmodule

`default_nettype wire
