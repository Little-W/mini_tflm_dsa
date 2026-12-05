`timescale 1ns/1ps
module pool_integration_tb;
  logic clk=0, rst_n=0, enable=1, flush=0, valid=0, average=0, ready=0;
  logic in_ready, out_valid, busy, error;
  logic signed [31:0] value=0;
  logic [4:0] taps=0;
  logic signed [15:0] data;
  logic [3:0] tag_in=0, tag_out;
  int passed=0;
  always #5 clk=~clk;
  s16_pool_shared_finish #(.p_max_taps(16),.p_tag_width(4),.p_dividers(2)) dut (
    .clk(clk),.rst_n(rst_n),.i_enable(enable),.i_flush(flush),.i_valid(valid),
    .o_ready(in_ready),.i_average(average),.i_value(value),.i_valid_taps(taps),
    .i_activation_min(-16'sd100),.i_activation_max(16'sd100),.i_tag(tag_in),
    .o_valid(out_valid),.i_ready(ready),.o_busy(busy),.o_data(data),.o_tag(tag_out),.o_error(error));
  task automatic request(input bit a,input int v,input int n,input int t);
    @(negedge clk); average=a; value=v; taps=5'(n); tag_in=4'(t); valid=1;
    do @(posedge clk); while (!in_ready);
    @(negedge clk); valid=0;
  endtask
  task automatic result(input int expected,input int t,input bit e);
    wait(out_valid); #1;
    if (data!==16'(expected) || tag_out!==4'(t) || error!==e) $fatal(1,"result got %0d tag %0d error %0d",data,tag_out,error);
    repeat (3) begin @(posedge clk); #1; if (!out_valid || data!==16'(expected) || tag_out!==4'(t)) $fatal(1,"backpressure"); end
    @(negedge clk); ready=1; @(negedge clk); ready=0;
    passed++;
  endtask
  initial begin
    repeat(2) @(negedge clk); rst_n=1;
    request(1,5,2,1); result(2,1,0);
    request(1,7,2,2); result(4,2,0);
    request(1,-5,2,3); result(-2,3,0);
    request(1,-7,2,4); result(-4,4,0);
    request(1,9,2,10); request(1,-11,2,11);
    result(4,10,0); result(-6,11,0);
    request(0,150,1,5); result(100,5,0);
    request(0,5,0,6); result(0,6,1);
    request(1,10,17,7); result(0,7,1);
    request(1,91,3,8); repeat(3) @(negedge clk); flush=1;
    @(negedge clk); flush=0; repeat(40) @(negedge clk);
    if (out_valid || busy) $fatal(1,"flush");
    request(0,17,1,8); wait(out_valid); @(negedge clk); flush=1; #1;
    if (out_valid) $fatal(1,"flush output");
    @(negedge clk); flush=0;
    request(0,-200,1,9); result(-100,9,0);
    if (passed != 10) $fatal(1,"unexpected result count %0d",passed);
    $display("pool_integration_tb PASS results=%0d",passed); $finish;
  end
  initial begin #20000; $fatal(1,"timeout"); end
endmodule
