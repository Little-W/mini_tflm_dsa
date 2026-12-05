`timescale 1ns/1ps
module tb_32bit_split;
  logic clk=0;
  always #5 clk=~clk;
  logic rst_n=0, i_flush=0, i_initialize=0, i_issue_valid=0;
  logic [1023:0] i_bias='0;
  logic [4:0] i_issue_base=0;
  logic [7:0] i_issue_mask=0;
  logic [127:0] i_activation='0;
  logic [63:0] i_weight='0;
  logic i_snapshot_request=0, i_snapshot_ready=0;
  wire o_issue_ready, o_snapshot_valid, o_pending, o_snapshot_overflow;
  wire [1023:0] o_snapshot_data;

  s16_dw_vector_accum_grouped dut (.*);

  task automatic initialize(input logic signed [63:0] bias_value);
    @(negedge clk);
    rst_n=0; i_flush=0; i_initialize=0; i_issue_valid=0;
    i_snapshot_request=0; i_snapshot_ready=0; i_issue_base=0; i_issue_mask=0;
    i_activation='0; i_weight='0; i_bias='0;
    for (int lane=0; lane<16; lane++) i_bias[64*lane+:64]=bias_value;
    repeat (2) @(negedge clk);
    rst_n=1; i_initialize=1;
    @(negedge clk); i_initialize=0;
  endtask

  task automatic issue(input logic [4:0] base, input logic [7:0] mask,
                       input logic signed [15:0] activation,
                       input logic signed [7:0] weight_value);
    @(negedge clk);
    i_issue_base=base; i_issue_mask=mask; i_activation='0; i_weight='0;
    i_activation[15:0]=activation; i_weight[7:0]=weight_value; i_issue_valid=1;
    @(posedge clk); #1; i_issue_valid=0;
  endtask

  task automatic expect_data(input int lane, input logic [63:0] expected,
                             input logic expected_overflow, input string name);
    if (o_snapshot_data[64*lane+:64] !== expected ||
        o_snapshot_overflow !== expected_overflow)
      $fatal(1,"%s lane=%0d data=%h overflow=%b",name,lane,
             o_snapshot_data[64*lane+:64],o_snapshot_overflow);
    $display("PASS %s",name);
  endtask

  initial begin
    initialize(64'sh0000_0000_7fff_ffff);
    issue(0,8'h01,16'sd1,8'sd1);
    expect_data(0,64'h0000_0000_8000_0000,1'b0,"wide bias plus product");
    @(posedge clk); #1;
    expect_data(0,64'h0000_0000_8000_0000,1'b0,"committed product sum");

    initialize(64'sh0000_0001_0000_0000);
    i_bias='0;
    issue(0,8'h01,16'sd1,8'sd1);
    expect_data(0,64'h0000_0001_0000_0001,1'b0,"captured 64-bit bias");

    initialize(64'sd5);
    issue(5'd8,8'h01,16'sd2,8'sd1);
    expect_data(8,64'd7,1'b0,"second accumulator group");
    expect_data(0,64'd5,1'b0,"unselected accumulator lane");

    initialize(64'sd0);
    force dut.accum[0]=32'h7fff_ffff;
    issue(0,8'h01,16'sd1,8'sd1);
    expect_data(0,64'hffff_ffff_8000_0000,1'b1,"32-bit accumulator overflow");
    release dut.accum[0];
    @(posedge clk); #1;
    if (!o_snapshot_overflow) $fatal(1,"overflow did not remain sticky");
    @(negedge clk); i_flush=1;
    @(posedge clk); #1;
    if (o_snapshot_overflow || o_pending) $fatal(1,"flush did not clear pending error state");

    initialize(64'sd21);
    issue(0,8'h01,16'sd3,8'sd1);
    @(negedge clk); i_snapshot_request=1; i_snapshot_ready=0;
    #1;
    if (!o_snapshot_valid || o_snapshot_data[63:0] !== 64'd24)
      $fatal(1,"snapshot stall did not preserve the result");
    @(posedge clk); #1;
    if (o_snapshot_data[63:0] !== 64'd24) $fatal(1,"stalled snapshot changed");
    @(negedge clk); i_snapshot_ready=1;
    @(posedge clk); #1;
    if (o_snapshot_data[63:0] !== 64'd21 || o_pending)
      $fatal(1,"snapshot acceptance did not restore bias state");

    initialize(64'sd0);
    i_bias[40]=1'bx; i_initialize=1;
    @(negedge clk); i_initialize=0;
    if (!$isunknown(o_snapshot_data[63:0])) $fatal(1,"bias X did not propagate");

    $display("S16_ACCUM_32BIT_SPLIT_PASS");
    $finish;
  end
endmodule
