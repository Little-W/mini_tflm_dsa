`timescale 1ns/1ps
module tb_match_fourstate;
  logic [28:0] a,b;
  wire old29,new29,old28,new28;
  int checks=0;
  conv_descriptor_match #(.p_width(29),.p_preserve_groups(1),.p_reduce_group_width(6),.p_preserve_result(0)) u_old29 (.i_a(a),.i_b(b),.o_equal(old29));
  conv_descriptor_match #(.p_width(29),.p_preserve_groups(0),.p_preserve_result(0)) u_new29 (.i_a(a),.i_b(b),.o_equal(new29));
  conv_descriptor_match #(.p_width(28),.p_preserve_groups(1),.p_reduce_group_width(6),.p_preserve_result(0)) u_old28 (.i_a(a[27:0]),.i_b(b[27:0]),.o_equal(old28));
  conv_descriptor_match #(.p_width(28),.p_preserve_groups(0),.p_preserve_result(0)) u_new28 (.i_a(a[27:0]),.i_b(b[27:0]),.o_equal(new28));
  task automatic verify;
    #1;
    if(old29 !== new29 || old28 !== new28)$fatal(1,"four-state mismatch: %b %b",a,b);
    checks++;
  endtask
  initial begin
    for(int n=0;n<10000;n++)begin a=29'($urandom);b=29'($urandom);verify();end
    for(int bitnum=0;bitnum<29;bitnum++)begin
      a='0;b='0;a[bitnum]=1'bx;verify();
      a='0;b='0;b[bitnum]=1'bz;verify();
      a='0;b='0;a[bitnum]=1'bx;b[(bitnum+1)%29]=1;verify();
    end
    $display("MATCH_FOURSTATE_PASS checks=%0d",checks);$finish;
  end
endmodule
