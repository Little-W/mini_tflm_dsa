`timescale 1ns/1ps
module bridge_completion_tb;
  logic clk=0,rst_n=0,start=0,flush=0,abort=0,grant=0,data_valid=0,write_ready=0,write_busy=0,write_done=0,write_error=0,dma_idle=0;
  wire start_ready,data_ready,req,wr_start,valid,done,error,cancelled;
  wire [63:0] data;wire [7:0] mask;
  always #5 clk=~clk;
  s16_output_dma_bridge #(.p_bus_width(64)) dut (
    .clk,.rst_n,.i_flush(flush),.i_dma_abort(abort),.i_start(start),.o_start_ready(start_ready),
    .i_base(32'h1000),.i_count(5'd1),.i_data_valid(data_valid),.o_data_ready(data_ready),
    .i_channel(5'd0),.i_data(16'sd321),.o_dw_wr_req(req),.i_dw_wr_granted(grant),.o_dw_wr_start(wr_start),
    .o_dw_wr_base(),.o_dw_wr_rows(),.o_dw_wr_burst_len_m1(),.o_dw_src_wdata(data),.o_dw_src_wmask(mask),
    .o_dw_src_wvalid(valid),.i_dw_src_wready(write_ready),.i_dw_wr_busy(write_busy),.i_dw_wr_done(write_done),
    .i_dw_wr_error(write_error),.i_dma_idle(dma_idle),.o_done(done),.o_error(error),.o_cancelled(cancelled));
  task automatic tick; @(posedge clk);#1;@(negedge clk); endtask
  task automatic begin_write;
    if(!start_ready)$fatal(1,"not ready");start=1;tick();start=0;
    if(!req)$fatal(1,"request missing");grant=1;write_busy=1;tick();grant=0;
    if(!data_ready)$fatal(1,"input not ready");data_valid=1;tick();data_valid=0;
    repeat(4) begin if(done)$fatal(1,"early done under backpressure");tick();end
    if(!valid || mask!==8'h03 || data[15:0]!==16'd321)$fatal(1,"write data mismatch");
    write_ready=1;tick();write_ready=0;
  endtask
  initial begin
    repeat(2)tick();rst_n=1;tick();
    begin_write();repeat(4)begin if(done)$fatal(1,"done before write response");tick();end
    write_done=1;tick();write_done=0;
    repeat(3)begin if(done)$fatal(1,"completed while write busy");tick();end
    write_busy=0;tick();
    if(!done || error || cancelled)$fatal(1,"normal completion blocked by unrelated DMA");tick();
    begin_write();write_done=1;write_error=1;tick();write_done=0;write_error=0;write_busy=0;
    repeat(3)begin if(done)$fatal(1,"error completed before drain");tick();end
    dma_idle=1;tick();if(!done || !error)$fatal(1,"write error missing");dma_idle=0;tick();
    start=1;tick();start=0;abort=1;tick();abort=0;tick();abort=1;tick();abort=0;
    repeat(3)begin if(done)$fatal(1,"abort completed before drain");tick();end
    dma_idle=1;tick();if(!done || !cancelled)$fatal(1,"abort missing");dma_idle=0;tick();
    start=1;tick();start=0;flush=1;tick();flush=0;
    repeat(3)begin if(done)$fatal(1,"flush completed before drain");tick();end
    dma_idle=1;tick();if(!done || !cancelled)$fatal(1,"flush missing");dma_idle=0;tick();
    begin_write();write_done=1;flush=1;tick();write_done=0;flush=0;write_busy=0;
    repeat(3)begin if(done)$fatal(1,"response with flush completed before drain");tick();end
    dma_idle=1;tick();if(!done || !cancelled)$fatal(1,"flush and response cancellation missing");dma_idle=0;tick();
    begin_write();rst_n=0;tick();rst_n=1;write_busy=0;tick();
    if(!start_ready || done)$fatal(1,"reset did not clear outstanding write");
    $display("BRIDGE_COMPLETION_PASS normal=1 delayed_response=1 busy=1 backpressure=1 error=1 abort=1 repeat_abort=1 flush=1 flush_response=1 reset=1");$finish;
  end
  initial begin #20000;$fatal(1,"timeout");end
endmodule
