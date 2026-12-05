`default_nettype none
// 对真实顶层的状态、总线错误、中止和排空过程进行周期检查。
module s16_top_assertions #(
    parameter int p_drain_limit = 64
) (
    input logic clk,
    input logic rst_n,
    input logic i_task_active,
    input logic i_start_fire,
    input logic i_done_fire,
    input logic i_terminal,
    input logic i_terminal_seen,
    input logic i_abort_idle,
    input logic i_abort_done,
    input logic i_abort_pending,
    input logic i_core_reset_active,
    input logic i_bvalid,
    input logic i_bready,
    input logic [1:0] i_bresp,
    input logic i_dma_bus_error,
    input logic i_task_fault,
    input logic i_range_event,
    input logic i_range_task_match,
    input logic i_bus_event,
    input logic i_bus_task_match,
    input logic i_range_seen,
    input logic i_bus_seen,
    input logic i_dma_idle,
    input logic i_axi_idle,
    input logic i_bridge_idle,
    input logic i_internal_idle,
    input logic i_storage_idle,
    input logic i_core_gate_enable,
    input logic i_npu_busy,
    input logic [4:0] i_status
);
    int unsigned drain_cycles;

    // DMA 对握手完成的 B 错误响应寄存一个周期。
    assert property (@(posedge clk) disable iff (!rst_n)
        i_bvalid && i_bready && i_bresp[1] |=> i_dma_bus_error);
    // 当前任务发现全局 DMA 错误后，顶层必须发起中止。
    assert property (@(posedge clk) disable iff (!rst_n)
        i_task_active && i_abort_idle && i_dma_bus_error |-> i_task_fault);
    assert property (@(posedge clk) disable iff (!rst_n)
        i_task_active && i_abort_idle && i_dma_bus_error |=> i_abort_pending);
    assert property (@(posedge clk) disable iff (!rst_n)
        i_abort_pending && !i_done_fire |=> i_abort_pending);

    // 同周期发布状态也必须包含当前范围和总线事件。
    assert property (@(posedge clk) disable iff (!rst_n)
        i_task_active && i_range_task_match && i_range_event |=> i_range_seen || i_status[0]);
    assert property (@(posedge clk) disable iff (!rst_n)
        i_task_active && i_bus_task_match && i_bus_event |=> i_bus_seen || i_status[2]);

    // 状态寄存器的变化发生在发布边沿，前一拍必须已经满足完整排空条件。
    assert property (@(posedge clk) disable iff (!rst_n)
        $rose(i_status[3]) |-> $past((i_terminal || i_terminal_seen) && i_dma_idle && i_axi_idle &&
            i_bridge_idle && i_internal_idle && !i_core_reset_active));
    assert property (@(posedge clk) disable iff (!rst_n)
        $rose(i_status[3]) && $past(i_abort_pending) |-> $past(i_abort_done));
    assert property (@(posedge clk) disable iff (!rst_n)
        i_status[3] && !i_start_fire |=> $stable(i_status));
    assert property (@(posedge clk) disable iff (!rst_n)
        i_npu_busy || !i_axi_idle |-> i_core_gate_enable);

    // 仅在外部响应已结束且共享存储空闲的条件持续时，检查桥能否在有限周期内退出中止。
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) drain_cycles <= 0;
        else if (i_abort_pending && i_dma_idle && i_axi_idle && i_storage_idle &&
                 !i_core_reset_active && !i_bridge_idle)
            drain_cycles <= drain_cycles + 1;
        else drain_cycles <= 0;
    end
    assert property (@(posedge clk) disable iff (!rst_n) drain_cycles < p_drain_limit);
endmodule
`default_nettype wire
