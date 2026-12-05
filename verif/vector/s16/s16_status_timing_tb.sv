`timescale 1ns/1ps
module s16_status_timing_tb;
  logic clk=0,rst_n=0,start=0,track=1,ack=0,task_active=1;
  logic abort_idle=1,abort_done=0,task_fault=0,engine_done=0;
  logic raw_dma_idle=1,conv_busy=0,cache_idle=1,axi_idle=1,bridge_idle=1,internal_idle=1,core_reset=0;
  logic range_error=0,bus_error=0,abort_event=0;
  wire ready,terminal,dma_idle;wire [4:0] status;
  always #5 clk=~clk;
  s16_status_qualification q (.i_task_active(task_active),.i_abort_idle(abort_idle),.i_abort_done(abort_done),
    .i_task_fault(task_fault),.i_engine_done(engine_done),.i_dma_idle(raw_dma_idle),.i_conv_busy(conv_busy),
    .i_operand_cache_idle(cache_idle),.o_terminal(terminal),.o_dma_idle(dma_idle));
  s16_status_capture dut (.clk(clk),.rst_n(rst_n),.i_start_valid(start),.i_start_track(track),.o_start_ready(ready),
    .i_completion_accepted(ack),.i_terminal(terminal),.i_range_task_match(task_active),.i_bus_task_match(task_active),
    .i_abort_task_match(task_active),.i_range_error(range_error),.i_bus_error(bus_error),.i_abort(abort_event),
    .i_dma_idle(dma_idle),.i_axi_idle(axi_idle),.i_bridge_idle(bridge_idle),.i_internal_idle(internal_idle),
    .i_core_reset_active(core_reset),.o_status(status));
  task automatic edge_check_not_published;
    @(posedge clk);#1;if(status[3])$fatal(1,"Status published before completion and drain");@(negedge clk);
  endtask
  initial begin
    repeat(2) @(negedge clk);rst_n=1;wait(ready);start=1;@(posedge clk);@(negedge clk);start=0;
    abort_idle=0;task_fault=1;engine_done=1;range_error=1;bus_error=1;abort_event=1;
    edge_check_not_published();range_error=0;bus_error=0;abort_event=0;
    abort_done=1;conv_busy=1;edge_check_not_published();conv_busy=0;cache_idle=0;edge_check_not_published();
    cache_idle=1;bridge_idle=0;edge_check_not_published();bridge_idle=1;axi_idle=0;edge_check_not_published();
    axi_idle=1;internal_idle=0;edge_check_not_published();internal_idle=1;core_reset=1;edge_check_not_published();
    core_reset=0;ack=1;@(posedge clk);#1;if(status!==5'b11111)$fatal(1,"Events not retained");
    @(negedge clk);ack=0;if(ready)$fatal(1,"Accepted new task before terminal withdrawal");
    abort_done=0;task_active=0;#1;if(!ready)$fatal(1,"Completion acknowledgement not retained");
    start=1;track=0;@(posedge clk);#1;if(status!==0)$fatal(1,"New task did not clear status");
    $display("S16_STATUS_TIMING_PASS range_bus_abort=1 drain=1 same_cycle_ack=1");$finish;
  end
  initial begin #10000;$fatal(1,"Status timing timeout");end
endmodule
