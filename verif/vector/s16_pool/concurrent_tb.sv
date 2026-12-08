`timescale 1ns/1ps
module concurrent_tb;
  logic clk=0, rst_n=0, valid=0, average=1, ready=0;
  logic in_ready, out_valid, busy, error;
  logic signed [31:0] value=0;
  logic [4:0] taps=1;
  logic signed [15:0] data;
  logic [3:0] tag_in=0, tag_out;
  always #5 clk=~clk;
  s16_pool_shared_finish #(.p_max_taps(16),.p_tag_width(4),.p_dividers(3)) dut (
    .clk(clk),.rst_n(rst_n),.i_enable(1'b1),.i_flush(1'b0),.i_valid(valid),
    .o_ready(in_ready),.i_average(average),.i_value(value),.i_valid_taps(taps),
    .i_activation_min(-16'sd100),.i_activation_max(16'sd100),.i_tag(tag_in),
    .o_valid(out_valid),.i_ready(ready),.o_busy(busy),.o_data(data),.o_tag(tag_out),.o_error(error));

  task automatic send(input int v, input int n, input int t);
    @(negedge clk); valid=1; average=1; value=v; taps=5'(n); tag_in=4'(t);
    do @(posedge clk); while (!in_ready);
    @(negedge clk); valid=0;
  endtask
  task automatic receive(input int expected, input int t, input bit e);
    wait(out_valid); @(negedge clk);
    if (data!==16'(expected) || tag_out!==4'(t) || error!==e)
      $fatal(1,"result got data=%0d tag=%0d error=%0d",data,tag_out,error);
    ready=1; @(posedge clk); @(negedge clk); ready=0;
  endtask
  initial begin
    repeat(2) @(negedge clk); rst_n=1;
    send(7,2,1); send(-11,2,2); send(300,3,3);
    if (dut.u_average.lane_busy !== 3'b111 || dut.pending !== 2'd3)
      $fatal(1,"three dividers not concurrently occupied");
    valid=1; value=17; taps=3; tag_in=4;
    repeat(4) begin @(posedge clk); if (in_ready) $fatal(1,"full accepted request"); end
    @(negedge clk); valid=0; average=0;
    #1; if (in_ready) $fatal(1,"mode switch accepted with pending average");
    wait(out_valid); @(negedge clk);
    repeat(4) begin
      if (!out_valid || data!==16'sd4 || tag_out!==4'd1 || error)
        $fatal(1,"output changed under backpressure");
      @(negedge clk);
    end
    receive(4,1,0);
    send(17,3,4);
    receive(-6,2,0); receive(100,3,0); receive(6,4,0);
    @(negedge clk); if (busy || out_valid) $fatal(1,"queue failed to drain");
    valid=1; average=0; value=-150; taps=1; tag_in=5;
    @(posedge clk); if (!in_ready) $fatal(1,"mode switch failed after drain");
    @(negedge clk); valid=0;
    receive(-100,5,0);
    $display("concurrent_tb PASS requests=5 concurrent=3 blocked=full,mode backpressure=4 ordered=5 wrap=1");
    $finish;
  end
  initial begin #20000; $fatal(1,"timeout"); end
endmodule
