`timescale 1ns/1ps
module s16_write_abort_grant_tb #(parameter int BUS_WIDTH=64);
  logic clk=0,rst_n=0,start=0,grant=0,abort=0;
  wire ready,req,wr_start,done,error,cancelled;
  always #5 clk=~clk;
  s16_output_dma_bridge #(.p_bus_width(BUS_WIDTH)) dut (
    .clk(clk),.rst_n(rst_n),.i_flush(1'b0),.i_dma_abort(abort),.i_start(start),.o_start_ready(ready),
    .i_base(32'h1000),.i_count(5'd1),.i_data_valid(1'b0),.o_data_ready(),.i_channel(5'd0),.i_data(16'sd0),
    .o_dw_wr_req(req),.i_dw_wr_granted(grant),.o_dw_wr_start(wr_start),.o_dw_wr_base(),.o_dw_wr_rows(),
    .o_dw_wr_burst_len_m1(),.o_dw_src_wdata(),.o_dw_src_wmask(),.o_dw_src_wvalid(),.i_dw_src_wready(1'b0),
    .i_dw_wr_busy(1'b0),.i_dw_wr_done(1'b0),.i_dw_wr_error(1'b0),.i_dma_idle(1'b1),
    .o_done(done),.o_error(error),.o_cancelled(cancelled));
  initial begin
    repeat(2) @(negedge clk);rst_n=1;wait(ready);@(negedge clk);start=1;
    @(negedge clk);start=0;wait(req);grant=1;abort=1;#1;
    if(req || wr_start) $fatal(1,"Write request started during abort");
    @(posedge clk);@(negedge clk);grant=0;
    wait(done);#1;if(!cancelled || error) $fatal(1,"Incorrect cancellation result");
    $display("S16_ABORT_GRANT_PASS BUS=%0d",BUS_WIDTH);$finish;
  end
endmodule
