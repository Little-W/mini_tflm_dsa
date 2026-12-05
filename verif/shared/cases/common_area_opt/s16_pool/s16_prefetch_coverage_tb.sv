module s16_prefetch_coverage_tb;
  logic clk=0;
  always #5 clk=!clk;
  logic rst_n=0,flush=0,req=0,rsp=0,last=0,rsp_error=0,consume=0;
  logic [1:0] req_slot,rsp_slot,consume_slot;
  logic [31:0] req_pos,consume_pos,col;
  logic [15:0] active;
  logic [7:0] mask;
  logic consume_ok,fault;
  s16_prefetch_coverage dut (
    .clk(clk),.rst_n(rst_n),.i_flush(flush),.i_request_fire(req),.i_request_slot(req_slot),
    .i_request_position(req_pos),.i_active(active),.i_response_fire(rsp),.i_response_slot(rsp_slot),
    .i_response_column(col),.i_response_mask(mask),.i_response_last(last),.i_response_error(rsp_error),
    .i_consume_fire(consume),.i_consume_slot(consume_slot),.i_consume_position(consume_pos),
    .o_consume_ok(consume_ok),.o_fault(fault));
  task automatic request(input int slot,input int position);
    @(negedge clk);req=1;req_slot=2'(slot);req_pos=32'(position);active=16'h0003;
    @(posedge clk);#1;@(negedge clk);req=0;
  endtask
  task automatic response(input int slot,input logic [7:0] bits,input bit final_beat);
    @(negedge clk);rsp=1;rsp_slot=2'(slot);col=0;mask=bits;last=final_beat;
    @(posedge clk);#1;@(negedge clk);rsp=0;last=0;
  endtask
  task automatic accept(input int slot,input int position,input bit ok);
    @(negedge clk);consume=1;consume_slot=2'(slot);consume_pos=32'(position);#1;
    if(consume_ok!==ok) $fatal(1,"槽位所有权或覆盖错误");
    @(posedge clk);#1;if(fault!==!ok) $fatal(1,"消费故障标志错误");
    @(negedge clk);consume=0;
  endtask
  task automatic clear_fault;
    @(negedge clk);flush=1;@(posedge clk);#1;@(negedge clk);flush=0;
  endtask
  initial begin
    active=0;req_slot=0;rsp_slot=0;consume_slot=0;req_pos=0;consume_pos=0;col=0;mask=0;
    repeat(2) @(negedge clk);rst_n=1;
    // 不同位置的请求同时在途，后续位置先完成。
    request(0,10);request(1,11);response(1,8'h03,1);response(0,8'h03,1);
    accept(0,10,1);accept(1,11,1);
    // 四个槽位同时预取，按另一顺序完成并按输出顺序消费。
    request(0,100);request(1,101);request(2,102);request(3,103);
    response(2,8'h03,1);response(0,8'h03,1);response(3,8'h03,1);response(1,8'h03,1);
    accept(0,100,1);accept(1,101,1);accept(2,102,1);accept(3,103,1);
    // 消费位置不匹配必须报错。
    request(2,12);response(2,8'h03,1);accept(2,13,0);clear_fault();
    // 总数量正确但重复元素导致覆盖失败。
    request(3,14);response(3,8'h01,0);response(3,8'h01,1);accept(3,14,0);clear_fault();
    // 同一槽位完成旧请求并接收新请求，两者的位置不能混淆。
    request(0,-1);
    @(negedge clk);req=1;req_slot=0;req_pos=0;active=16'h0003;
    rsp=1;rsp_slot=0;col=0;mask=8'h03;last=1;
    @(posedge clk);#1;@(negedge clk);req=0;rsp=0;last=0;
    accept(0,-1,1);response(0,8'h03,1);accept(0,0,1);
    // 已完成槽位可在消费同拍分配给后续位置。
    request(2,21);response(2,8'h03,1);
    @(negedge clk);req=1;req_slot=2;req_pos=22;active=16'h0003;
    consume=1;consume_slot=2;consume_pos=21;#1;if(!consume_ok) $fatal(1,"同拍槽位消费失败");
    @(posedge clk);#1;if(fault) $fatal(1,"同拍槽位交接产生错误");
    @(negedge clk);req=0;consume=0;response(2,8'h03,1);accept(2,22,1);
    // 请求与单拍响应同时到达时，后续请求应获得独立的位置。
    @(negedge clk);req=1;req_slot=1;req_pos=40;active=16'h0003;
    rsp=1;rsp_slot=1;col=0;mask=8'h03;last=1;
    @(posedge clk);#1;@(negedge clk);req=0;rsp=0;last=0;accept(1,40,1);
    request(1,41);response(1,8'h03,1);accept(1,41,1);
    // DMA 错误必须与该槽位及其输出位置一起保存。
    request(1,32'h7fffffff);
    @(negedge clk);rsp=1;rsp_slot=1;col=0;mask=8'h03;last=1;rsp_error=1;
    @(posedge clk);#1;@(negedge clk);rsp=0;last=0;rsp_error=0;
    accept(1,32'h7fffffff,0);clear_fault();
`ifndef VERILATOR
    // 未知响应掩码不能掩盖对已见通道的重复覆盖。
    request(2,15);response(2,8'h01,0);
    @(negedge clk);rsp=1;rsp_slot=2;col=0;mask=8'b0000001x;last=1;
    @(posedge clk);#1;@(negedge clk);rsp=0;last=0;
    accept(2,15,0);clear_fault();
`endif
    // 预取尚未返回期间清除所有状态。
    request(0,20);@(negedge clk);flush=1;@(posedge clk);#1;@(negedge clk);flush=0;
    accept(0,20,0);clear_fault();
    // 无效输入含未知值时不得影响后续新配置。
    @(negedge clk);col='x;mask='x;req_pos='x;rsp_slot='x;
    request(3,32'h80000000);response(3,8'h03,1);accept(3,32'h80000000,1);
    // 异步复位清除所有已完成的槽位。
    request(2,33);response(2,8'h03,1);@(negedge clk);rst_n=0;#1;
    consume_slot=2;consume_pos=33;#1;if(consume_ok) $fatal(1,"复位后槽位仍有效");
    @(negedge clk);rst_n=1;
    $display("跨位置预取所有权及覆盖检查通过");
    $finish;
  end
endmodule
