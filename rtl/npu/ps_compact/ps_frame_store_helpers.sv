// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Consolidated single-caller ps_frame_store helper modules (6 modules).

// --- ps_frame_prepare_branch.sv ---
// 以保存的请求资格和帧关系选择空闲接收或完成交接的部分和帧分支。
// 同址单行提交仍优先于新帧读取，分支条件在最终组合层统一合并。
(* keep_hierarchy = "yes" *)
module ps_frame_prepare_branch (
    input wire logic i_request_qualified, // 已保存的合法且容量足够的待处理请求
    input wire logic i_initial_or_other, // 新请求初始化数据或访问不同的帧编号
    input wire logic i_encoder_done, // 编码器在本周期完成一行提交
    input wire logic i_commit_next_complete, // 当前提交后本帧的全部行已完成
    input wire logic i_single_row, // 当前帧只包含一行数据
    input wire logic i_branch_enable, // 当前命令状态允许选择此接收分支
    output logic o_ready // 当前请求可由所选分支接收
);
    assign o_ready = i_request_qualified && i_branch_enable &&
        (i_initial_or_other || !i_encoder_done || !i_commit_next_complete || !i_single_row);
endmodule

// --- ps_frame_prepare_enable.sv ---
// 依据保存的请求资格与当前帧完成状态形成新帧准备使能。
// 帧控制和返回队列的完成条件并行准备，在本模块中直接选择当前命令槽。
(* keep_hierarchy = "yes" *)
module ps_frame_prepare_enable (
    input wire logic i_request_qualified, // 已保存的合法且容量足够的待处理请求
    input wire logic i_command_present, // 当前命令槽已保存一个帧命令
    input wire logic i_control_complete, // 当前帧控制状态已满足完成条件
    input wire logic i_data_idle, // 同步读取和解码返回队列均已空闲
    output logic o_eligible // 当前周期可以准备所保存的新帧
);
    assign o_eligible = i_request_qualified &&
        (!i_command_present || (i_control_complete && i_data_idle));
endmodule

// --- ps_frame_ready_select.sv ---
// 合并已保存帧、空闲槽和当前帧完成后的接收资格，直接产生请求就绪信号。
(* keep_hierarchy = "yes" *)
module ps_frame_ready_select (
    input wire logic i_request, // 当前周期存在待接收的帧请求。
    input wire logic i_fault, // 部分和存储处于容量故障状态。
    input wire logic i_existing, // 已保存且尚未接受的命令已经完成读取准备。
    input wire logic i_idle, // 空闲命令槽已满足新帧准备条件。
    input wire logic i_completing, // 当前命令完成后可以立即接收新帧。
    input wire logic i_data_idle, // 返回流水线与解码队列均已清空。
    output logic o_ready // 当前帧请求可以在本周期被接收。
);
    assign o_ready = i_request && !i_fault &&
        (i_existing || i_idle || (i_completing && i_data_idle));
endmodule

// --- ps_frame_read_enable.sv ---
// 合并首行与后续行读取资格，帧接受脉冲只经过一次末级选择。
(* keep_hierarchy = "yes" *)
module ps_frame_read_enable (
    input wire logic i_request, // 当前帧请求仍然有效。
    input wire logic i_accept, // 当前周期接受帧命令。
    input wire logic i_accept_permit = 1'b1, // 当前执行模式允许接受命令使用部分和存储。
    input wire logic i_accepted, // 当前帧命令已经接受。
    input wire logic i_first_ready, // 首行状态及同地址访问检查允许读取。
    input wire logic i_continue_ready, // 后续行状态和解码缓冲空间允许读取。
    input wire logic i_fault, // 当前存储容量或访问状态存在错误。
    output logic o_read_enable // 当前周期向部分和存储发出读取请求。
);
    (* keep = 1 *) logic requested_read, accepted_read;
    // 请求状态和接受资格分别提前准备，接受脉冲仅参与最后的二路选择。
    assign requested_read = !i_fault &&
        ((i_request && i_first_ready) || ((i_request || i_accepted) && i_continue_ready));
    assign accepted_read = !i_fault && i_continue_ready && i_accept_permit;
    assign o_read_enable = requested_read || (i_accept && accepted_read);
endmodule

// --- ps_frame_address_increment.sv ---
// 计算部分和帧的下一行地址，结果按地址位宽自然回绕。
(* keep_hierarchy = "yes" *)
module ps_frame_address_increment #(
    parameter int unsigned p_width = 12
) (
    input wire logic [p_width-1:0] i_address, // 当前行地址。
    output logic [p_width-1:0] o_next // 递增一行后的模地址。
);
    assign o_next = i_address + p_width'(1);
endmodule

// --- ps_raw_address.sv ---
// 常量除法通过倒数乘法估计商，再修正商与余数，输出线性位置的存储映射。
module ps_raw_address #(
    parameter integer WIDTH=13,
    parameter integer DIVISOR=5
) (
    input wire [WIDTH-1:0] linear /* 部分和原始数据的线性存储字位置 */,
    output wire [WIDTH-1:0] quotient /* 线性位置除以物理存储块数得到的块内地址 */,
    output wire [2:0] remainder /* 线性位置对应的物理存储块编号 */
);
    // 向上取整的定点倒数生成商估计，高位截取保留所需的整数部分。
    localparam [WIDTH:0] RECIPROCAL = (WIDTH+1)'(
        ((64'd1 << WIDTH) + 64'($unsigned(DIVISOR)) - 64'd1) / 64'($unsigned(DIVISOR)));
    wire [2*WIDTH:0] product=linear*RECIPROCAL;
    wire [WIDTH:0] estimate=product[2*WIDTH:WIDTH];
    wire [WIDTH+3:0] scaled_estimate=estimate*(WIDTH+4)'(DIVISOR);
    // 商估计对应的乘积越过输入时，商减一，余数补回一个除数。
    wire overshot=scaled_estimate>(WIDTH+4)'(linear);
    wire [WIDTH+3:0] residual=(WIDTH+4)'(linear)-scaled_estimate+
        (overshot ? (WIDTH+4)'(DIVISOR) : (WIDTH+4)'(0));
    assign quotient=WIDTH'(estimate-overshot);
    assign remainder=3'(residual);
endmodule

`default_nettype wire
