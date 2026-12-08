`timescale 1ns/1ps
module bias_compare_case #(parameter int BUS=64)(output logic done);
  logic clk=0,rst_n=0,flush=0,start=0,present=0,valid=0,err=0;
  logic [4:0] active=0;
  logic [31:0] offset=0;
  logic [BUS-1:0] data=0;
  wire ref_ready,ref_fault,dut_ready,dut_fault;
  wire signed [63:0] ref_bias[16],dut_bias[16];
  int unsigned seed=32'h51a70f11+BUS;
  always #5 clk=~clk;
  s16_bias_loader #(.p_bus_width(BUS)) r(.clk(clk),.rst_n(rst_n),.i_flush(flush),.i_start(start),
    .i_bias_present(present),.i_active(active),.i_valid(valid),.i_byte_offset(offset),.i_data(data),
    .i_error(err),.o_ready(ref_ready),.o_fault(ref_fault),.o_bias(ref_bias));
  s16_bias_loader_mask #(.p_bus_width(BUS)) d(.clk(clk),.rst_n(rst_n),.i_flush(flush),.i_start(start),
    .i_bias_present(present),.i_active(active),.i_valid(valid),.i_byte_offset(offset),.i_data(data),
    .i_error(err),.o_ready(dut_ready),.o_fault(dut_fault),.o_bias(dut_bias));
  initial begin
    done=0; repeat(2) @(negedge clk);rst_n=1;
    for(int i=0;i<20000;i++) begin
      start=($unsigned($random(seed))%23==0);flush=($unsigned($random(seed))%101==0);
      present=1'($random(seed));active=5'($unsigned($random(seed))%20);
      valid=1'($random(seed));err=($unsigned($random(seed))%59==0);
      offset=32'(($unsigned($random(seed))%20)*8);
      if(BUS==32 && 1'($random(seed))) offset=offset+4;
      if($unsigned($random(seed))%47==0) offset=offset+1;
      data=BUS'($random(seed));
`ifdef FOUR_STATE
      if (i%113==0) active[2]=1'bx;
      if (i%157==0) offset[3]=1'bx;
      if (i%193==0) present=1'bx;
      if (i%211==0) valid=1'bx;
      if (i%223==0) err=1'bx;
      if (i%227==0) data[0]=1'bx;
`endif
      @(posedge clk);#1;
      if({ref_ready,ref_fault} !== {dut_ready,dut_fault}) $fatal(1,"control mismatch BUS=%0d cycle=%0d",BUS,i);
      for(int n=0;n<16;n++) if(ref_bias[n] !== dut_bias[n]) $fatal(1,"bias mismatch BUS=%0d cycle=%0d lane=%0d",BUS,i,n);
      @(negedge clk);
    end
    $display("BIAS COMPARE PASS BUS=%0d cycles=20000",BUS);done=1;
  end
endmodule
module bias_compare_tb;
  wire a,b;
  bias_compare_case #(.BUS(32)) c32(.done(a));
  bias_compare_case #(.BUS(64)) c64(.done(b));
  initial begin wait(a && b);$finish;end
endmodule
