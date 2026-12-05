`timescale 1ns/1ps
module pool_coverage_tb;
  logic clk=0, rst_n=0, flush=0, request=0, response=0, last=0, response_error=0, consume=0;
  logic slot=0; logic [3:0] active=4'b1111; logic [1:0] mask=0; logic [31:0] column=0;
  logic ok, fault;
  always #5 clk=~clk;
  s16_prefetch_coverage #(.p_channels(4),.p_lanes(2),.p_slots(2),.p_position_width(8)) dut (
    .clk(clk),.rst_n(rst_n),.i_flush(flush),.i_request_fire(request),.i_request_slot(slot),
    .i_request_position(8'd9),.i_active(active),.i_response_fire(response),.i_response_slot(slot),
    .i_response_column(column),.i_response_mask(mask),.i_response_last(last),
    .i_response_error(response_error),.i_consume_fire(consume),.i_consume_slot(slot),
    .i_consume_position(8'd9),.o_consume_ok(ok),.o_fault(fault));
  task automatic start_request;
    @(negedge clk); request=1; @(negedge clk); request=0;
  endtask
  task automatic beat(input int col,input bit final_beat,input bit err);
    @(negedge clk); response=1; column=col; mask=2'b11; last=final_beat; response_error=err;
    @(negedge clk); response=0; last=0; response_error=0;
  endtask
  initial begin
    repeat(2) @(negedge clk); rst_n=1;
    start_request(); beat(0,0,0); beat(2,1,0);
    #1; if (!ok || fault) $fatal(1,"valid coverage");
    consume=1; @(negedge clk); consume=0;
    start_request(); beat(0,0,0); beat(0,1,0);
    repeat(2) @(negedge clk); if (!fault) $fatal(1,"duplicate coverage");
    flush=1; @(negedge clk); flush=0; if (fault) $fatal(1,"flush fault");
    start_request(); beat(0,1,1); repeat(2) @(negedge clk);
    if (!fault) $fatal(1,"response error");
    $display("pool_coverage_tb PASS"); $finish;
  end
  initial begin #3000; $fatal(1,"timeout"); end
endmodule
