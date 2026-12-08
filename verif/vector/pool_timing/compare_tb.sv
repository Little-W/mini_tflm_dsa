`timescale 1ns/1ps
`ifndef PRODUCTION_POOL_COVERAGE
`include "verif/vector/pool_timing/s16_window_coverage.sv"
`endif

module compare_tb;
  logic clk=0, rst_n=0, flush=0, req=0, rsp=0, last=0, err=0;
  logic [1:0] req_slot=0, rsp_slot=0;
  logic [15:0] active=0;
  logic [31:0] column=0;
  logic [7:0] mask=0;
  wire ref_valid, ref_error, ref_protocol, dut_valid, dut_error, dut_protocol;
  wire [1:0] ref_slot, dut_slot;
  int unsigned seed=32'hca72f61;
  always #5 clk=~clk;
  reference_coverage r(.clk(clk),.rst_n(rst_n),.i_flush(flush),.i_request_fire(req),
    .i_request_slot(req_slot),.i_active(active),.i_response_fire(rsp),.i_response_slot(rsp_slot),
    .i_column(column),.i_mask(mask),.i_last(last),.i_response_error(err),
    .o_done_valid(ref_valid),.o_done_slot(ref_slot),.o_done_error(ref_error),.o_protocol_error(ref_protocol));
  s16_window_coverage d(.clk(clk),.rst_n(rst_n),.i_flush(flush),.i_request_fire(req),
    .i_request_slot(req_slot),.i_active(active),.i_response_fire(rsp),.i_response_slot(rsp_slot),
    .i_column(column),.i_mask(mask),.i_last(last),.i_response_error(err),
    .o_done_valid(dut_valid),.o_done_slot(dut_slot),.o_done_error(dut_error),.o_protocol_error(dut_protocol));
  task automatic check(input int n);
    if ({ref_valid,ref_slot,ref_error,ref_protocol} !== {dut_valid,dut_slot,dut_error,dut_protocol})
      $fatal(1,"output mismatch cycle %0d",n);
    if (r.open_slot !== d.open_slot || r.error_slot !== d.error_slot)
      $fatal(1,"slot state mismatch cycle %0d",n);
    for (int s=0;s<4;s++) begin
      if (r.expected[s] !== d.expected[s] || r.seen[s] !== d.seen[s])
        $fatal(1,"coverage state mismatch cycle %0d slot %0d",n,s);
    end
  endtask
  initial begin
    repeat (2) @(negedge clk);
    rst_n=1;
    for (int n=0;n<12000;n++) begin
      req=1'($random(seed)); rsp=1'($random(seed));
      req_slot=2'($random(seed)); rsp_slot=2'($random(seed));
      active=16'($random(seed)); mask=8'($random(seed));
      column=32'($unsigned($random(seed))%22); last=1'($random(seed)); err=1'($random(seed));
      flush=(n%127==0);
`ifdef FOUR_STATE
      if(n%113==0) active[3]=1'bx;
      if(n%157==0) mask[2]=1'bx;
      if(n%193==0) column[3]=1'bx;
      if(n%211==0) req=1'bx;
      if(n%223==0) rsp_slot[0]=1'bx;
`endif
      @(posedge clk); #1; check(n);
      @(negedge clk);
    end
    $display("COMPARE PASS cycles=12000");
    $finish;
  end
endmodule
