`timescale 1ns/1ps
module tb_shared_lane;
  logic clk=0,rst_n=0,en=1,clear=0,valid=0,wide=0,s16=0,lane_enable=1;
  logic signed [31:0] value=0,multiplier=0,offset=0,minimum=-32768,maximum=32767;
  logic signed [63:0] wide_value=0;
  logic signed [6:0] shift=0;
  logic [6:0] amount=0;
  wire out_valid,out_error;
  wire signed [7:0] result8;
  wire signed [15:0] result16;
  int checks=0;
  always #5 clk=!clk;
  requant_compute_lane dut (.clk(clk),.rst_n(rst_n),.i_en(en),.i_clear(clear),.i_valid(valid),
    .i_lane_enable(lane_enable),.i_value(value),.i_wide_mode(wide),.i_wide_value(wide_value),.i_wide_shift(shift),
    .i_multiplier(multiplier),.i_factor_multiplier(multiplier),.i_amount(amount),.i_s16(s16),.i_dst_offset(offset),
    .i_activation_min(minimum),.i_activation_max(maximum),.o_valid(out_valid),.o_wide_error(out_error),
    .o_s8(result8),.o_s16(result16));
  function automatic longint signed rounded_product(input longint signed prod,input int n);
    logic [63:0] mask,discard,half;
    longint signed quotient;
    begin
      if(n==0) return prod;
      quotient=prod>>>n;
      mask=(64'h1<<n)-1;
      discard=$unsigned(prod)&mask;half=64'h1<<(n-1);
      return quotient+longint'(discard>half || (discard==half && quotient[0]));
    end
  endfunction
  function automatic longint signed expected_wide(input longint signed a,input int signed b,input int shift_value);
    logic [31:0] mag;
    logic [16:0] reduced;
    longint signed factor,product;
    begin
      mag=b[31] ? (~$unsigned(b)+32'd1) : $unsigned(b);
      reduced={1'b0,mag[31:16]}+17'(mag[15] && ((|mag[14:0]) || mag[16]));
      if(!b[31] && reduced>32767) reduced=32767;
      factor=b[31] ? -longint'(reduced) : longint'(reduced);
      product=a*factor;
      return rounded_product(product,15-shift_value);
    end
  endfunction
  task automatic submit(input int index,input bit wide_mode,input bit expect_error);
    longint signed expected,raw;
    logic [47:0] raw48;
    int signed expected8,expected16;
    @(negedge clk);en=1;valid=1;wide=wide_mode;s16=wide_mode;lane_enable=1;
    value=$signed($urandom);multiplier=$signed($urandom);offset=wide_mode ? 0 : -5;
    minimum=wide_mode ? -30000 : -110;maximum=wide_mode ? 30000 : 100;
    if(wide_mode) begin
      raw48=48'({$urandom,$urandom});wide_value=$signed({{16{raw48[47]}},raw48});
      shift=7'($urandom_range(0,38)-31);amount=7'(15-$signed(shift));
      if(index==0) begin wide_value=64'sd4295098368;multiplier=32'sh40008000;shift=-17;amount=32;end
      if(expect_error) begin wide_value=64'sh0000800000000000;end
      raw=expected_wide(wide_value,multiplier,int'($signed(shift)));
    end else begin
      amount=7'($urandom_range(8,46));shift=0;
      raw=rounded_product(longint'(value)*longint'(multiplier),int'(amount))+longint'(offset);
    end
    expected=raw<longint'(minimum) ? longint'(minimum) : (raw>longint'(maximum) ? longint'(maximum) : raw);
    expected8=expected>127 ? 127 : (expected< -128 ? -128 : int'(expected));
    expected16=expected>32767 ? 32767 : (expected< -32768 ? -32768 : int'(expected));
    if(expect_error) begin expected8=0;expected16=0;end
    @(posedge clk);#1;@(negedge clk);valid=0;
    while(!out_valid) begin en=($urandom_range(0,3)!=0);@(negedge clk);end
    if(out_error!==expect_error || (wide_mode ? result16!==16'(expected16) : result8!==8'(expected8)))
      $fatal(1,"结果错误 idx=%0d wide=%0d val=%0d mult=%0d shift=%0d actual=%0d expected=%0d error=%0d",
        index,wide_mode,wide_mode?wide_value:longint'(value),multiplier,wide_mode?int'($signed(shift)):int'(amount),
        wide_mode?int'(result16):int'(result8),wide_mode?expected16:expected8,out_error);
    checks++;
    en=1;@(negedge clk);
  endtask
  initial begin
    repeat(3) @(negedge clk);rst_n=1;
    for(int i=0;i<500;i++) submit(i,0,0);
    for(int i=0;i<500;i++) submit(i,1,0);
    submit(501,1,1);
    $display("共享量化流水测试通过 samples=%0d",checks);$finish;
  end
endmodule
