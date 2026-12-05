// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none
// 保存任务故障，并在全部请求与响应排空后发布软件可读取的状态。
module s16_status_capture (
    input wire logic clk, rst_n,
    input wire logic i_start_valid, i_start_track,
    output logic o_start_ready,
    input wire logic i_completion_accepted, i_terminal,
    input wire logic i_range_task_match, i_bus_task_match, i_abort_task_match,
    input wire logic i_range_error, i_bus_error, i_abort,
    input wire logic i_dma_idle, i_axi_idle, i_bridge_idle, i_internal_idle, i_core_reset_active,
    output logic [4:0] o_status
);
    logic active, completion_retired, terminal_seen, range_seen, bus_seen, abort_seen;
    logic start_fire, drained, publish_fire;

    assign o_start_ready = !active && completion_retired && !i_terminal;
    assign start_fire = i_start_valid && o_start_ready;
    assign drained = i_dma_idle && i_axi_idle && i_bridge_idle && i_internal_idle && !i_core_reset_active;
    assign publish_fire = active && (terminal_seen || i_terminal) && drained;

    // 故障随任务保存在系统复位域，发布时合并同周期事件。
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            active <= 1'b0;
            completion_retired <= 1'b1;
            terminal_seen <= 1'b0;
            range_seen <= 1'b0;
            bus_seen <= 1'b0;
            abort_seen <= 1'b0;
            o_status <= '0;
        end else if (start_fire) begin
            active <= i_start_track;
            completion_retired <= !i_start_track;
            terminal_seen <= 1'b0;
            range_seen <= i_start_track && i_range_task_match && i_range_error;
            bus_seen <= i_start_track && i_bus_task_match && i_bus_error;
            abort_seen <= i_start_track && i_abort_task_match && i_abort;
            o_status <= '0;
        end else if (active) begin
            terminal_seen <= terminal_seen || i_terminal;
            range_seen <= range_seen || (i_range_task_match && i_range_error);
            bus_seen <= bus_seen || (i_bus_task_match && i_bus_error);
            abort_seen <= abort_seen || (i_abort_task_match && i_abort);
            if (publish_fire) begin
                active <= 1'b0;
                completion_retired <= i_completion_accepted;
                o_status <= {abort_seen || (i_abort_task_match && i_abort), 1'b1,
                             bus_seen || (i_bus_task_match && i_bus_error), 1'b1,
                             range_seen || (i_range_task_match && i_range_error)};
            end
        end else if (o_status[3] && i_completion_accepted) begin
            completion_retired <= 1'b1;
        end
    end
endmodule
`default_nettype wire
