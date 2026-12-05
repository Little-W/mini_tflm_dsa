module s16_global_coverage_tb;
  logic clk=0;
  always #5 clk=!clk;
  logic rst_n=0,flush=0,start=0,response=0,done=0,response_error=0;
  logic [15:0] active;
  logic [8:0] expected_taps;
  logic [3:0] expected_mask,valid_mask;
  logic [3:0][3:0] channel;
  logic [3:0][8:0] tap_index;
  logic done_valid,error;
  s16_global_coverage dut (
    .clk(clk),.rst_n(rst_n),.i_flush(flush),.i_start(start),.i_active(active),
    .i_expected_taps(expected_taps),.i_response_valid(response),.i_expected_mask(expected_mask),
    .i_valid_mask(valid_mask),.i_channel(channel),.i_tap_index(tap_index),.i_done(done),
    .i_response_error(response_error),.o_done_valid(done_valid),.o_error(error));
  task automatic begin_read(input logic [15:0] lanes,input int count);
    @(negedge clk); active=lanes; expected_taps=9'(count); start=1;
    @(posedge clk); #1; @(negedge clk); start=0;
  endtask
  task automatic beat(input logic [3:0] expected_bits,input logic [3:0] valid_bits,
      input logic [15:0] channels,input logic [35:0] taps,input bit finish,input bit bad,input bit expect_bad);
    @(negedge clk); response=1; expected_mask=expected_bits; valid_mask=valid_bits;
    channel=channels; tap_index=taps; done=finish; response_error=bad;
    @(posedge clk); #1;
    if(finish && (!done_valid || error!==expect_bad)) $fatal(1,"原始读取覆盖结果错误");
    @(negedge clk); response=0; done=0; response_error=0;
  endtask
  initial begin
    active=0; expected_taps=0; expected_mask=0; valid_mask=0; channel=0; tap_index=0;
    repeat(2) @(negedge clk); rst_n=1;
    // 三个通道、三个位置跨三个总线拍；第二个拍在不同位置之间衔接。
    begin_read(16'h0007,3);
    beat(4'hf,4'hf,{4'd0,4'd2,4'd1,4'd0},{9'd1,9'd0,9'd0,9'd0},0,0,0);
    beat(4'hf,4'hf,{4'd1,4'd0,4'd2,4'd1},{9'd2,9'd2,9'd1,9'd1},0,0,0);
    beat(4'h1,4'h1,{12'd0,4'd2},{27'd0,9'd2},1,0,0);
    // 单通道一拍包含四个不同位置。
    begin_read(16'h0001,4);
    beat(4'hf,4'hf,16'h0000,{9'd3,9'd2,9'd1,9'd0},1,0,0);
    // 位零缺失而其他元素有效，不得仅按其余位计数。
    begin_read(16'h0007,1);
    beat(4'h7,4'h6,{4'd0,4'd2,4'd1,4'd0},{9'd0,9'd0,9'd0,9'd0},1,0,1);
    // 重复通道、重复位置、越界通道和位置缺失均报错。
    begin_read(16'h0003,1);
    beat(4'h3,4'h3,{4'd0,4'd0,4'd0,4'd0},'0,1,0,1);
    begin_read(16'h0001,2);
    beat(4'h3,4'h3,16'h0000,'0,1,0,1);
    begin_read(16'h0003,1);
    beat(4'h3,4'h3,{4'd0,4'd0,4'd2,4'd0},'0,1,0,1);
    begin_read(16'h0003,1);
    beat(4'h1,4'h1,16'h0000,'0,1,0,1);
    begin_read(16'h0001,1);
    beat(4'h1,4'h1,16'h0000,'0,1,1,1);
    // 对稀疏活动通道仍按通道号顺序核对。
    begin_read(16'h0088,1);
    beat(4'h3,4'h3,{4'd0,4'd0,4'd7,4'd3},'0,1,0,0);
    $display("global_pool 分段覆盖及错误检测通过");
    $finish;
  end
endmodule
