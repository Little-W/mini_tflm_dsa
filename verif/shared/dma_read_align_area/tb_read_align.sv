`timescale 1ns/1ps
module tb_read_align;
  bit clk=0;always #1 clk=~clk;
  logic [63:0] current_word,previous_word,ref_data,opt_data,ref_q,opt_q;
  logic [2:0] offset;
  logic crossing;
  read_align_reference a(.*,.aligned(ref_data));
  read_align_candidate b(.*,.aligned(opt_data));
  always @(posedge clk) begin ref_q<=ref_data;opt_q<=opt_data;end
  initial begin
    current_word='0;previous_word='0;offset=0;crossing=0;
    for(int t=0;t<10000;t++) begin
      @(negedge clk);current_word={$urandom,$urandom};previous_word={$urandom,$urandom};
      offset=3'($urandom);crossing=1'($urandom);
      #0.1;if(ref_data!==opt_data) $fatal(1,"combinational mismatch");
      @(posedge clk);#0.1;if(ref_q!==opt_q) $fatal(1,"registered mismatch");
    end
    $display("dma read alignment comparison passed");$finish;
  end
endmodule
