`timescale 1ns/1ps
module requant_numeric_boundary_tb;
  logic clk=0,rst_n=0,en=1,clear=0,valid=0,wide=0,s16=1;
  logic signed [31:0] value[4], minimum[4], maximum[4];
  logic signed [63:0] wide_value[4];
  logic signed [31:0] multiplier=1,factor=32'sh40000000,offset=0;
  logic [6:0] amount=1;
  wire [3:0] out_valid,out_error;
  wire signed [7:0] result8[4];
  wire signed [15:0] result16[4];
  int checks=0;
  always #5 clk=~clk;
  for(genvar lane=0;lane<4;lane++) begin : g_lane
    requant_compute_lane dut(.clk,.rst_n,.i_en(en),.i_clear(clear),.i_valid(valid),.i_lane_enable(1'b1),
      .i_value(value[lane]),.i_wide_mode(wide),.i_wide_value(wide_value[lane]),.i_wide_shift(7'sd0),
      .i_multiplier(multiplier),.i_factor_multiplier(factor),.i_amount(amount),.i_s16(s16),
      .i_dst_offset(offset),.i_activation_min(minimum[lane]),.i_activation_max(maximum[lane]),
      .o_valid(out_valid[lane]),.o_wide_error(out_error[lane]),.o_s8(result8[lane]),.o_s16(result16[lane]));
  end
  task automatic execute(input int scenario,input int e0,e1,e2,e3);
    int expected[4];
    expected[0]=e0;expected[1]=e1;expected[2]=e2;expected[3]=e3;
    @(negedge clk);valid=1;
    @(negedge clk);valid=0;
    wait(out_valid==4'hf);#1;
    for(int lane=0;lane<4;lane++) begin
      if(out_error[lane] || (s16 ? result16[lane]!==16'(expected[lane]) : result8[lane]!==8'(expected[lane])))
        $fatal(1,"scenario=%0d lane=%0d expected=%0d s16=%0d s8=%0d error=%b",scenario,lane,expected[lane],result16[lane],result8[lane],out_error[lane]);
      checks++;
    end
    @(negedge clk);en=0;
    repeat(3) begin
      @(posedge clk);#1;
      if(out_valid!==4'hf)$fatal(1,"valid changed during stall");
      for(int lane=0;lane<4;lane++)
        if(s16 ? result16[lane]!==16'(expected[lane]) : result8[lane]!==8'(expected[lane]))
          $fatal(1,"result changed during stall");
    end
    @(negedge clk);en=1;@(posedge clk);#1;
    if(out_valid!==0)$fatal(1,"output did not advance");
  endtask
  initial begin
    for(int i=0;i<4;i++) begin value[i]=0;wide_value[i]=0;minimum[i]=-32768;maximum[i]=32767;end
    repeat(3) @(negedge clk);rst_n=1;
    value[0]=1;value[1]=3;value[2]=5;value[3]=-3;
    maximum[1]=1;minimum[2]=3;minimum[3]=-1;
    execute(0,0,1,3,-1);
    @(negedge clk);multiplier=65536;amount=16;
    for(int i=0;i<4;i++)begin minimum[i]=-32768;maximum[i]=32767;end
    value[0]=32'sh7fffffff;value[1]=32'sh80000000;value[2]=32768;value[3]=-32769;
    minimum[2]=-1000;maximum[2]=1000;minimum[3]=-30000;maximum[3]=30000;
    execute(1,32767,-32768,1000,-30000);
    @(negedge clk);s16=0;multiplier=1;amount=0;offset=5;
    value[0]=124;value[1]=-133;value[2]=122;value[3]=-126;
    minimum[0]=-100;maximum[0]=100;minimum[1]=-127;maximum[1]=127;
    minimum[2]=-128;maximum[2]=126;minimum[3]=-120;maximum[3]=127;
    execute(2,100,-127,126,-120);
    @(negedge clk);s16=1;wide=1;amount=15;offset=0;
    for(int i=0;i<4;i++)begin minimum[i]=-32768;maximum[i]=32767;end
    wide_value[0]=1;wide_value[1]=3;wide_value[2]=-1;wide_value[3]=-3;
    execute(3,0,2,0,-2);
    if(checks!=16)$fatal(1,"incorrect check count");
    $display("REQUANT_NUMERIC_BOUNDARY_PASS cases=4 lanes=4 checks=%0d",checks);$finish;
  end
  initial begin #10000;$fatal(1,"timeout");end
endmodule
