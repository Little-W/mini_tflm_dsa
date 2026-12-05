`timescale 1ns/1ps
module tb_s16_window_coalesce;
  logic clk=0,rst_n=0,clear=0,input_s16=0,in_valid=0,in_ready,in_last=0,in_error=0;
  logic [3:0] in_col=0,out_col;
  logic signed [15:0] in_data[8],out_data[8];
  logic [7:0] in_mask=0,out_mask;
  logic out_valid,out_ready=0,out_last,out_error,busy;
  int seed=32'h148e34,expected_total=0,received=0,packets=0,cycles=0,stalls=0,four_state_samples=0;
  bit prior_stall=0;
  bit check_packets=1;
  logic [3:0] held_col;
  logic [7:0] held_mask;
  logic held_last;
  logic [127:0] held_data;
  always #5 clk=~clk;
  s16_window_coalesce dut (.*);
  always @(negedge clk) if (rst_n && input_s16 && check_packets) out_ready=(($random(seed)&3)!=0);
  always @(posedge clk) begin
    if (rst_n && input_s16 && check_packets) begin
      cycles++;
      if (prior_stall) begin
        if (!out_valid || out_col!==held_col || out_mask!==held_mask || out_last!==held_last)
          $fatal(1,"output metadata changed during stall");
        for (int lane=0;lane<8;lane++) if (out_data[lane]!==held_data[16*lane +: 16])
          $fatal(1,"output data changed during stall");
      end
      prior_stall=out_valid && !out_ready;
      if (prior_stall) stalls++;
      held_col=out_col;held_mask=out_mask;held_last=out_last;
      for (int lane=0;lane<8;lane++) held_data[16*lane +: 16]=out_data[lane];
      if (out_valid && out_ready) begin
        int amount;
        amount=expected_total-received>8 ? 8 : expected_total-received;
        if (out_col!==4'(received) || out_last!==(received+amount==expected_total) || out_error)
          $fatal(1,"output position mismatch");
        for(int lane=0;lane<8;lane++) begin
          if(out_mask[lane] !== (lane<amount)) $fatal(1,"output mask mismatch");
          if(lane<amount && out_data[lane]!==16'(received+lane-20)) $fatal(1,"output element mismatch");
        end
        received+=amount;
        if(out_last) packets++;
      end
    end
  end
  task automatic send_packet(input int total,input int split);
    int pos,amount;
    expected_total=total;received=0;pos=0;
    while(pos<total) begin
      amount=(pos==0 ? split : 8);
      if(amount>total-pos) amount=total-pos;
      @(negedge clk);in_valid=1;in_col=4'(pos);in_mask='0;in_last=(pos+amount==total);
      for(int lane=0;lane<8;lane++) begin
        in_data[lane]=16'(pos+lane-20);
        if(lane<amount) in_mask[lane]=1;
      end
      do @(posedge clk);while(!in_ready);
      @(negedge clk);in_valid=0;pos+=amount;
    end
    wait(received==total);@(negedge clk);
  endtask
  initial begin
    if ($value$plusargs("SEED=%d",seed)) $display("S16_COALESCE_SEED value=%0d",seed);
    for(int lane=0;lane<8;lane++) in_data[lane]=16'(lane*19-80);
    repeat(3) @(posedge clk);@(negedge clk);rst_n=1;
    // 直接透传在全部握手组合下保持数据、掩码和控制不变。
    for(int i=0;i<16;i++) begin
      in_valid=1'(i);out_ready=1'(i>>1);in_last=1'(i>>2);in_error=1'(i>>3);in_mask=8'ha5;in_col=4'd3;#1;
      if(in_ready!==out_ready || out_valid!==in_valid || out_col!==in_col || out_mask!==in_mask ||
         out_last!==in_last || out_error!==in_error) $fatal(1,"S8 bypass mismatch");
      for(int lane=0;lane<8;lane++) if(out_data[lane]!==in_data[lane]) $fatal(1,"S8 bypass data mismatch");
    end
    // 输入无效时，未知或高阻的数据及标记不得形成有效响应。
    for(int state=0;state<2;state++) begin
      @(negedge clk);in_valid=0;in_error=0;input_s16=1;out_ready=1;
      in_col=state ? 'z : 'x;in_mask=state ? 'z : 'x;in_last=state ? 1'bz : 1'bx;
      for(int lane=0;lane<8;lane++)in_data[lane]=state ? 'z : 'x;
      #1;if(out_valid!==0 || out_error!==0 || busy!==0)$fatal(1,"invalid four-state input affected output");
      @(posedge clk);#1;if(out_valid!==0 || out_error!==0 || busy!==0)$fatal(1,"four-state input changed state");
      four_state_samples++;
    end
    @(negedge clk);in_valid=0;in_error=0;input_s16=1;
    for(int total=1;total<=16;total++) for(int split=1;split<=8;split++) send_packet(total,split);
    if (!stalls || packets!=128) $fatal(1,"coverage incomplete");
    // 错误发生前接收的部分数据先输出，再报告终止错误。
    check_packets=0;out_ready=0;in_valid=1;in_col=0;in_mask=8'h07;in_last=0;
    in_data[0]=16'sh1234;in_data[1]=-16'sd1;in_data[2]=16'sh4567;
    do @(posedge clk);while(!in_ready);
    @(negedge clk);in_valid=0;in_error=1;
    @(posedge clk);#1;
    if (!out_valid || out_mask!==8'h07 || out_last || out_error ||
        out_data[0]!==16'sh1234 || out_data[1]!==-16'sd1 || out_data[2]!==16'sh4567)
      $fatal(1,"partial response not preserved before error");
    @(negedge clk);in_error=0;repeat(3) @(posedge clk);
    @(negedge clk);out_ready=1;@(posedge clk);#1;
    if (!out_error || out_valid) $fatal(1,"error was not reported after pending data");
    @(negedge clk);clear=1;@(posedge clk);#1;if(busy || out_error) $fatal(1,"clear did not remove error");
    @(negedge clk);clear=0;
    $display("S16_COALESCE_PASS packets=%0d four_state_samples=%0d cycles=%0d stalls=%0d",packets,four_state_samples,cycles,stalls);$finish;
  end
  initial begin #10000000;$fatal(1,"test timeout");end
endmodule
