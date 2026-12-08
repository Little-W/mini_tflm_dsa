`timescale 1ns/1ps
module tb_writeback_select;
  bit clk=0;always #1 clk=~clk;
  logic [511:0] result_words;
  logic request_byte_output;
  logic [2:0] source_group;
  logic [63:0] ref_data,opt_data,ref_q,opt_q;
  writeback_select_reference a(.*,.source_word(ref_data));
  writeback_select_candidate b(.*,.source_word(opt_data));
  always @(posedge clk) begin ref_q<=ref_data;opt_q<=opt_data;end
  initial begin
    result_words='0;request_byte_output=0;source_group=0;
    for(int t=0;t<10000;t++) begin
      @(negedge clk);request_byte_output=1'($urandom);source_group=3'($urandom);
      for(int j=0;j<16;j++) result_words[32*j+:32]=$urandom;
      #0.1;if(ref_data!==opt_data) $fatal(1,"combinational mismatch");
      @(posedge clk);#0.1;if(ref_q!==opt_q) $fatal(1,"registered mismatch");
    end
    $display("writeback select comparison passed");$finish;
  end
endmodule
