`timescale 1ns/1ps
module window_sparse_tb;
  logic clk=0,rst_n=0,clear=0,input_s16=1,in_valid=0,in_ready,in_last=0,in_error=0;
  logic [3:0] in_col=0,out_col;
  logic signed [15:0] in_data[8],out_data[8];
  logic [7:0] in_mask=0,out_mask;
  logic out_valid,out_ready=0,out_last,out_error,busy;
  always #5 clk=~clk;
  s16_window_coalesce dut(.*);
  task automatic send(input logic [7:0] mask,input logic last,input int value);
    @(negedge clk);in_valid=1;in_mask=mask;in_last=last;
    for(int i=0;i<8;i++)in_data[i]=16'(value+i);
    do @(posedge clk);while(!in_ready);
    @(negedge clk);in_valid=0;
  endtask
  task automatic check_first;
    if (!out_valid || out_col!=0 || out_mask!=8'h55 || out_last || out_error ||
        out_data[0]!=100 || out_data[2]!=102 || out_data[4]!=104 || out_data[6]!=201)
      $fatal(1,"sparse first output mismatch col=%0d mask=%h last=%b",out_col,out_mask,out_last);
  endtask
  initial begin
    for(int i=0;i<8;i++)in_data[i]=0;
    repeat(3) @(posedge clk);@(negedge clk);rst_n=1;
    send(8'h15,0,100);send(8'h0a,1,200);
    #1;check_first();repeat(5)begin @(posedge clk);#1;check_first();end
    @(negedge clk);out_ready=1;@(posedge clk);#1;
    if(!out_valid || out_col!=8 || out_mask!=1 || !out_last || out_error || out_data[0]!=203)
      $fatal(1,"sparse tail mismatch col=%0d mask=%h data=%0d",out_col,out_mask,out_data[0]);
    @(posedge clk);#1;if(out_valid || busy)$fatal(1,"output did not drain");
    @(negedge clk);out_ready=0;
    send(8'h05,0,300);#1;if(!busy || out_valid)$fatal(1,"partial data not retained");
    @(negedge clk);clear=1;@(posedge clk);#1;if(busy || out_valid)$fatal(1,"clear did not discard partial data");
    @(negedge clk);clear=0;
    send(8'h0f,0,400);#1;if(!busy)$fatal(1,"partial data absent before reset");
    @(negedge clk);rst_n=0;#1;if(busy || out_valid)$fatal(1,"reset did not discard partial data");
    @(negedge clk);rst_n=1;
    send(8'h02,1,500);#1;
    if(!out_valid || out_mask!=8'h02 || !out_last || out_data[1]!=501)$fatal(1,"post-reset output mismatch");
    @(negedge clk);out_ready=1;@(posedge clk);#1;if(out_valid || busy)$fatal(1,"post-reset output did not drain");
    $display("WINDOW_SPARSE_PASS");$finish;
  end
  initial begin #100000;$fatal(1,"timeout");end
endmodule
