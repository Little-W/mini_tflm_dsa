module s16_window_coverage_tb;
  logic clk=0;
  always #5 clk=!clk;
  logic rst_n=0, flush=0, req=0, rsp=0, last=0, response_error=0;
  logic [1:0] req_slot, rsp_slot, done_slot;
  logic [15:0] active;
  logic [31:0] column;
  logic [7:0] mask;
  logic done_valid, done_error, protocol_error;
  s16_window_coverage dut (
    .clk(clk),.rst_n(rst_n),.i_flush(flush),.i_request_fire(req),.i_request_slot(req_slot),
    .i_active(active),.i_response_fire(rsp),.i_response_slot(rsp_slot),.i_column(column),
    .i_mask(mask),.i_last(last),.i_response_error(response_error),
    .o_done_valid(done_valid),.o_done_slot(done_slot),.o_done_error(done_error),
    .o_protocol_error(protocol_error));

  task automatic request(input int slot, input logic [15:0] lanes);
    @(negedge clk); req=1; req_slot=2'(slot); active=lanes;
    @(posedge clk); #1; if(protocol_error) $fatal(1,"合法请求被拒绝");
    @(negedge clk); req=0;
  endtask
  task automatic beat(input int slot, input int col, input logic [7:0] lanes,
                      input bit finish, input bit fault, input bit expected_fault);
    @(negedge clk); rsp=1; rsp_slot=2'(slot); column=32'(col); mask=lanes; last=finish; response_error=fault;
    @(posedge clk); #1;
    if(finish && (!done_valid || done_slot!==2'(slot) || done_error!==expected_fault))
      $fatal(1,"覆盖结果错误 slot=%0d col=%0d mask=%h",slot,col,lanes);
    @(negedge clk); rsp=0; last=0; response_error=0;
  endtask

  initial begin
    req_slot=0; rsp_slot=0; active=0; column=0; mask=0;
    repeat(2) @(negedge clk); rst_n=1;
    // 尾通道、跨拍拆分与乱序都必须完整覆盖活动通道。
    request(0,16'h07ff); beat(0,8,8'h07,0,0,0); beat(0,0,8'hff,1,0,0);
    request(1,16'h8125); beat(1,8,8'h81,0,0,0); beat(1,0,8'h25,1,0,0);
    // 两拍总数等于活动通道数，但重复通道不能掩盖遗漏。
    request(2,16'h0003); beat(2,0,8'h01,0,0,0); beat(2,0,8'h01,1,0,1);
    request(3,16'h00ff); beat(3,0,8'h7f,1,0,1);
    request(0,16'h8000); beat(0,15,8'h03,1,0,1);
    request(0,16'h0003); beat(0,0,8'h03,1,1,1);
    request(0,16'h0003); request(1,16'h0007);
    beat(1,0,8'h07,1,0,0); beat(0,0,8'h03,1,0,0);
    // 完成旧请求和接收同槽位新请求允许在同一边沿发生。
    request(2,16'h0001);
    @(negedge clk); req=1; req_slot=2; active=16'h0006;
    rsp=1; rsp_slot=2; column=0; mask=1; last=1;
    @(posedge clk); #1; if(!done_valid || done_error || protocol_error) $fatal(1,"同槽位交接错误");
    @(negedge clk); req=0; rsp=0; last=0;
    beat(2,0,8'h06,1,0,0);
    // 同槽位旧请求尚未完成时再次接收请求，必须报告协议错误。
    request(3,16'h0003);
    @(negedge clk); req=1; req_slot=3; active=16'h0003;
    @(posedge clk); #1; if(!protocol_error) $fatal(1,"重复分配未报错");
    @(negedge clk); req=0; beat(3,0,8'h03,1,0,1);
    // 没有已分配槽位的响应不允许被视为成功。
    beat(0,0,8'h01,1,0,1);
    $display("窗口通道覆盖、异常及槽位交接测试通过");
    $finish;
  end
endmodule
