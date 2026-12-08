`timescale 1ns/1ps
module tb_conv_range;
  bit clk=0; always #1 clk=~clk;
  logic [34:0] i_base,i_lower,i_upper;
  logic i_block_cross,ref_valid,opt_valid,ref_q,opt_q;
  conv_coordinate_range a(.*,.o_valid(ref_valid));
  conv_coordinate_range_candidate b(.*,.o_valid(opt_valid));
  always @(posedge clk) begin ref_q<=ref_valid;opt_q<=opt_valid;end
  initial begin
    i_base=0;i_lower=0;i_upper=0;i_block_cross=0;
    for(int t=0;t<100000;t++) begin
      @(negedge clk);
      i_base=35'({$urandom,$urandom});i_lower=35'({$urandom,$urandom});i_upper=35'({$urandom,$urandom});
      if(t%3==0) i_base[34:16]=i_lower[34:16];
      if(t%5==0) i_base[34:16]=i_upper[34:16];
      if(t%11==0) i_base[15:0]=i_lower[15:0];
      if(t%13==0) i_base[15:0]=i_upper[15:0];
      i_block_cross=1'($urandom);
      #0.1;if(ref_valid!==opt_valid) $fatal(1,"combinational mismatch");
      @(posedge clk);#0.1;if(ref_q!==opt_q) $fatal(1,"registered mismatch");
    end
    $display("coordinate range comparison passed");$finish;
  end
endmodule
