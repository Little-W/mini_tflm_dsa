`timescale 1ns/1ps
module boundary_tb;
  logic clk=0, rst_n=0, valid=0, average=0, ready=0;
  logic in_ready, out_valid, busy, error;
  logic signed [31:0] value=0;
  logic [8:0] taps=0;
  logic signed [15:0] data;
  logic [4:0] tag_in=0, tag_out;
  int passed=0;
  always #5 clk=~clk;
  s16_pool_shared_finish #(.p_max_taps(256),.p_dividers(3)) dut (
    .clk(clk),.rst_n(rst_n),.i_enable(1'b1),.i_flush(1'b0),.i_valid(valid),
    .o_ready(in_ready),.i_average(average),.i_value(value),.i_valid_taps(taps),
    .i_activation_min(-16'sd32768),.i_activation_max(16'sd32767),.i_tag(tag_in),
    .o_valid(out_valid),.i_ready(ready),.o_busy(busy),.o_data(data),.o_tag(tag_out),.o_error(error));
  task automatic check(input bit a,input int v,input int n,input int expected,input bit err);
    @(negedge clk); average=a; value=v; taps=9'(n); tag_in=5'(passed); valid=1;
    do @(posedge clk); while (!in_ready);
    @(negedge clk); valid=0;
    wait(out_valid); #1;
    if (data!==16'(expected) || error!==err || tag_out!==5'(passed))
      $fatal(1,"case %0d got data=%0d error=%0d tag=%0d",passed,data,error,tag_out);
    repeat (2) begin @(posedge clk); #1;
      if (!out_valid || data!==16'(expected) || error!==err || tag_out!==5'(passed)) $fatal(1,"unstable result");
    end
    @(negedge clk); ready=1; @(negedge clk); ready=0; passed++;
  endtask
  initial begin
    repeat(2) @(negedge clk); rst_n=1;
    check(1,8388352,256,32767,0); check(1,-8388608,256,-32768,0);
    check(1,127,254,0,0); check(1,381,254,2,0);
    check(1,-127,254,0,0); check(1,-381,254,-2,0);
    check(0,-32768,256,-32768,0); check(0,32767,256,32767,0);
    check(0,42,257,0,1); check(1,42,257,0,1);
    $display("POOL_FINISH_BOUNDARY_PASS cases=%0d",passed); $finish;
  end
  initial begin #100000; $fatal(1,"timeout"); end
endmodule
