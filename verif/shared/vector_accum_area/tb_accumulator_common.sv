`timescale 1ns/1ps
module tb_accumulator_common;
  bit clk=0; always #1 clk=~clk;
  logic compute_fire,bias_write,constant_write;
  logic [31:0] result[8],bias[16],constant_data;
  logic [31:0] reference[16],candidate[16],ref_q[16],candidate_q[16];
  accumulator_reference a(.*,.write_data(reference));
  accumulator_common b(.*,.write_data(candidate));
  for(genvar i=0;i<16;i++) begin : g_check
    always @(posedge clk) begin ref_q[i]<=reference[i]; candidate_q[i]<=candidate[i]; end
  end
  initial begin
    compute_fire=0;bias_write=0;constant_write=0;constant_data=0;
    foreach(result[i]) result[i]=0;
    foreach(bias[i]) bias[i]=0;
    for(int t=0;t<10000;t++) begin
      @(negedge clk);
      compute_fire=1'($urandom);bias_write=1'($urandom);constant_write=1'($urandom);
      constant_data=$urandom;
      foreach(result[i]) result[i]=$urandom;
      foreach(bias[i]) bias[i]=$urandom;
`ifdef FOUR_STATE
      if(t%101==0) compute_fire=1'bx;
      if(t%103==0) bias_write=1'bz;
      if(t%107==0) constant_data[3]=1'bx;
`endif
      #0.1;
      foreach(reference[i]) if(reference[i]!==candidate[i]) $fatal(1,"combinational mismatch");
      @(posedge clk); #0.1;
      foreach(ref_q[i]) if(ref_q[i]!==candidate_q[i]) $fatal(1,"registered mismatch");
    end
    $display("accumulator common comparison passed");$finish;
  end
endmodule
