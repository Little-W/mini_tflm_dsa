`timescale 1ns/1ps
module increment_case #(parameter int W=32)(output bit done);
 bit clk=0;always #1 clk=~clk;
 logic [W-1:0] i_a,i_target;logic ref_value,opt_value,ref_q,opt_q;
 increment_reference #(.p_width(W)) a(.*,.o_equal(ref_value));
 increment_candidate #(.p_width(W)) b(.*,.o_equal(opt_value));
 always @(posedge clk) begin ref_q<=ref_value;opt_q<=opt_value;end
 initial begin
  done=0;i_a=0;i_target=0;
  for(int n=0;n<100000;n++)begin
   @(negedge clk);i_a=W'($urandom);i_target=W'($urandom);
   if(n%4==0)i_target=i_a+W'(1);
   if(n%7==0)i_a='1;
   if(n%11==0)i_target='0;
   #0.1;if(ref_value!==opt_value)$fatal(1,"W=%0d data",W);
   @(posedge clk);#0.1;if(ref_q!==opt_q)$fatal(1,"W=%0d registered",W);
  end
  done=1;
 end
endmodule
module tb_increment;
 bit a,b,c,d;
 increment_case #(.W(5)) w5(a);
 increment_case #(.W(16)) w16(b);
 increment_case #(.W(32)) w32(c);
 increment_case #(.W(29)) w29(d);
 initial begin wait(a&&b&&c&&d);$display("increment comparison passed");$finish;end
endmodule
