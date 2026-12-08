`timescale 1ns/1ps
module range_case #(parameter int W=35)(output bit done);
  bit clk=0; always #1 clk=~clk;
  logic [W-1:0] i_base,i_lower,i_upper;
  logic i_block_cross, ref_valid,opt_valid,ref_q,opt_q;
  conv_coordinate_range #(.p_width(W)) a(.*,.o_valid(ref_valid));
  conv_coordinate_range_candidate #(.p_width(W)) b(.*,.o_valid(opt_valid));
  always @(posedge clk) begin ref_q<=ref_valid;opt_q<=opt_valid;end
  initial begin
    done=0;i_base=0;i_lower=0;i_upper=0;i_block_cross=0;
    for(int t=0;t<50000;t++) begin
      @(negedge clk);
      i_base=W'({$urandom,$urandom});i_lower=W'({$urandom,$urandom});i_upper=W'({$urandom,$urandom});
      if(t%2==0)i_base[W-1:16]=i_lower[W-1:16];
      if(t%3==0)i_base[W-1:16]=i_upper[W-1:16];
      if(t%5==0)i_base[15:0]=i_lower[15:0];
      if(t%7==0)i_base[15:0]=i_upper[15:0];
      if(t%11==0)i_base[15:0]=16'hffff;
      if(t%13==0)i_base[15:0]=0;
      i_block_cross=1'($urandom);
      #0.1;if(ref_valid!==opt_valid)$fatal(1,"width %0d combinational",W);
      @(posedge clk);#0.1;if(ref_q!==opt_q)$fatal(1,"width %0d registered",W);
    end
    done=1;
  end
endmodule
module tb_conv_range_parameters;
  bit a,b,c,d;
  range_case #(.W(17)) w17(a);
  range_case #(.W(18)) w18(b);
  range_case #(.W(35)) w35(c);
  range_case #(.W(64)) w64(d);
  initial begin wait(a&&b&&c&&d);$display("parameter comparison passed");$finish;end
endmodule
