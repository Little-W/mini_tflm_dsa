`timescale 1ns/1ps
module tb_shared_multiplier;
  logic clk=0,en=0,wide=0;
  logic signed [31:0] value,multiplier,multiplier_delayed;
  logic signed [63:0] wide_value,product,product_delayed;
  logic [2:0] valid_pipe=0;
  longint signed expected_pipe[3], expected;
  logic [47:0] raw48;
  int checked=0;
  always #5 clk=!clk;
  always_ff @(posedge clk) if(en) multiplier_delayed<=multiplier;
  requant_shared_multiplier dut (.clk(clk),.i_en(en),.i_wide_mode(wide),.i_value(value),
    .i_wide_value(wide_value),.i_multiplier(multiplier),.o_product(product));
  requant_shared_multiplier #(.p_delayed_parameters(1'b1)) dut_delayed (
    .clk(clk),.i_en(en),.i_wide_mode(wide),.i_value(value),.i_wide_value(wide_value),
    .i_multiplier(multiplier_delayed),.o_product(product_delayed));
  function automatic longint signed reference_product(input bit wide_mode,input int signed a,
      input longint signed wide_a,input int signed b);
    logic [31:0] magnitude;
    logic [16:0] rounded;
    int signed coefficient;
    begin
      if(!wide_mode) return longint'(a)*longint'(b);
      magnitude=b[31] ? (~$unsigned(b)+32'd1) : $unsigned(b);
      rounded={1'b0,magnitude[31:16]}+17'(magnitude[15] && ((|magnitude[14:0]) || magnitude[16]));
      if(!b[31] && rounded>32767) rounded=32767;
      coefficient=b[31] ? -int'(rounded) : int'(rounded);
      return wide_a*longint'(coefficient);
    end
  endfunction
  initial begin
    value=0;wide_value=0;multiplier=0;multiplier_delayed=0;
    for(int cycle=0;cycle<7000;cycle++) begin
      @(negedge clk);en=($urandom_range(0,4)!=0);wide=1'($urandom);
      value=$signed($urandom);multiplier=$signed($urandom);
      raw48={$urandom,$urandom};wide_value=$signed({{16{raw48[47]}},raw48});
      if(cycle==0) begin wide=1;wide_value=64'sd4295098368;multiplier=32'sh40008000;end
      if(cycle==1) begin wide=0;value=32'sh80000000;multiplier=32'sh80000000;end
      expected=reference_product(wide,value,wide_value,multiplier);
      @(posedge clk);
      if(en) begin
        expected_pipe[2]=expected_pipe[1];expected_pipe[1]=expected_pipe[0];expected_pipe[0]=expected;
        valid_pipe={valid_pipe[1:0],1'b1};
      end
      #1;
      if(valid_pipe[2]) begin
        if(product!==expected_pipe[2] || product_delayed!==expected_pipe[2])
          $fatal(1,"共享乘积错误 cycle=%0d expected=%0d actual=%0d delayed=%0d",cycle,expected_pipe[2],product,product_delayed);
        checked++;
      end
    end
    if(checked<5000) $fatal(1,"测试数量不足");
    $display("Q31与Q15共享部分积测试通过 samples=%0d",checked);$finish;
  end
endmodule
