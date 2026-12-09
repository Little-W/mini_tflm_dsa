`timescale 1ns/1ps
module accum_tb;
  logic clk=0, rst_n=0, i_flush=0, i_initialize=0;
  logic [1023:0] i_bias=0;
  logic i_issue_valid=0;
  logic [4:0] i_issue_base=0;
  logic [7:0] i_issue_mask=0;
  logic [127:0] i_activation=0;
  logic [63:0] i_weight=0;
  logic i_snapshot_request=0, i_snapshot_ready=0;
  wire o_issue_ready, o_snapshot_valid, o_pending, o_snapshot_overflow;
  wire [1023:0] o_snapshot_data;
  always #5 clk=~clk;
  s16_dw_vector_accum_grouped dut (.*);

  task automatic init();
    @(negedge clk); i_initialize=1; i_issue_valid=0;
    @(negedge clk); i_initialize=0;
  endtask
  task automatic put(input int base, input int mask, input int act, input int weight);
    i_issue_base=5'(base); i_issue_mask=8'(mask);
    for(int j=0;j<8;j++) begin
      i_activation[j*16+:16]=16'(act); i_weight[j*8+:8]=8'(weight);
    end
    i_issue_valid=1; #1;
    if(!o_issue_ready) $fatal(1,"issue rejected");
    @(negedge clk);
  endtask
  task automatic check(input int lane,input logic [63:0] value,input bit overflow);
    if (o_pending) begin
      i_issue_valid = 1'b0;
      @(negedge clk);
    end
    #1;
    if(o_snapshot_data[lane*64+:64]!==value || o_snapshot_overflow!==overflow)
      $fatal(1,"lane=%0d actual=%h expected=%h overflow=%b expected=%b",lane,o_snapshot_data[lane*64+:64],value,o_snapshot_overflow,overflow);
  endtask
  initial begin
    repeat(2) @(negedge clk); rst_n=1;
    init();
    put(0,1,-32768,-128);
    put(0,1,32767,127);
    put(8,2,-32768,127);
    put(0,2,-1,-128);
    i_issue_valid=0;
    check(0,64'd8355713,0); check(1,64'd128,0);
    check(8,64'd0,0); check(9,-64'sd4161536,0);
    init();
    for(int n=0;n<511;n++) put(0,1,-32768,-128);
    check(0,64'd2143289344,0);
    put(0,1,-32768,-128);
    check(0,64'hffffffff80000000,1);
    i_issue_valid=0; @(negedge clk); check(0,64'hffffffff80000000,1);
    init();
    for(int n=0;n<512;n++) put(8,1,-32768,127);
    check(8,-64'sd2130706432,0);
    for(int n=0;n<4;n++) put(8,1,-32768,127);
    check(8,64'hffffffff80020000,0);
    put(8,1,-32768,127);
    check(8,64'h000000007fc28000,1);
    i_issue_valid=0;
    $display("DW_ACCUM_BOUNDARY_PASS"); $finish;
  end
  initial begin #200000; $fatal(1,"timeout"); end
endmodule
