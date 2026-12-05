module s16_spatial_pool_adapter_tb;
  logic clk=0;
  always #5 clk=!clk;
  logic rst_n=0, enable=1, flush=0, window_valid=0, window_ready, seal=0;
  logic [15:0] active=0;
  logic req=0,rsp=0,last=0,rsp_error=0;
  logic [1:0] req_slot=0,rsp_slot=0;
  logic [31:0] col=0;
  logic [7:0] mask=0;
  logic finish_valid=0,finish_ready,finish_last=1,average=1;
  logic signed [31:0] value=0;
  logic [8:0] taps=2;
  logic [7:0] tag=0,out_tag;
  logic out_valid,out_ready=0,error,fault,busy;
  logic signed [15:0] data;
  s16_spatial_pool_adapter #(.p_tag_width(8),.p_dividers(4)) dut (
    .clk(clk),.rst_n(rst_n),.i_enable(enable),.i_flush(flush),
    .i_window_valid(window_valid),.o_window_ready(window_ready),.i_active(active),.i_window_seal(seal),
    .i_request_fire(req),.i_request_slot(req_slot),.i_response_fire(rsp),.i_response_slot(rsp_slot),
    .i_response_column(col),.i_response_mask(mask),.i_response_last(last),.i_response_error(rsp_error),
    .i_finish_valid(finish_valid),.o_finish_ready(finish_ready),.i_finish_last(finish_last),
    .i_average(average),.i_value(value),.i_valid_taps(taps),.i_activation_min(-16'sd32768),
    .i_activation_max(16'sd32767),.i_tag(tag),.o_valid(out_valid),.i_ready(out_ready),
    .o_data(data),.o_tag(out_tag),.o_error(error),.o_fault(fault),.o_busy(busy));
  task automatic window_start(input logic [15:0] lanes);
    @(negedge clk); active=lanes; window_valid=1; #1;
    if(!window_ready) $fatal(1,"窗口未准备");
    @(posedge clk); #1; @(negedge clk); window_valid=0;
  endtask
  task automatic request(input int slot);
    @(negedge clk); req=1; req_slot=2'(slot);
    @(posedge clk); #1; @(negedge clk); req=0;
  endtask
  task automatic response(input int slot,input int column,input logic [7:0] bits,input bit final_beat);
    @(negedge clk); rsp=1; rsp_slot=2'(slot); col=32'(column); mask=bits; last=final_beat;
    @(posedge clk); #1; @(negedge clk); rsp=0; last=0;
  endtask
  task automatic finish(input int signed input_value,input int expected_value,input bit expected_error);
    @(negedge clk); finish_valid=1; value=input_value; tag=8'h42; average=1; taps=2;
    while(!finish_ready) @(negedge clk);
    @(posedge clk); #1; @(negedge clk); finish_valid=0;
    while(!out_valid) @(negedge clk);
    repeat(3) begin
      if(!out_valid || data!==16'(expected_value) || error!==expected_error || out_tag!==8'h42)
        $fatal(1,"输出结果、标签或保持错误");
      @(negedge clk);
    end
    out_ready=1; @(posedge clk); #1; @(negedge clk); out_ready=0;
  endtask
  initial begin
    repeat(2) @(negedge clk); rst_n=1;
    // 窗口启动与首个读取请求允许在同一时钟沿完成。
    @(negedge clk); active=16'h0003; window_valid=1; req=1; req_slot=0; #1;
    if(!window_ready) $fatal(1,"并发首请求未准备");
    @(posedge clk); #1; @(negedge clk); window_valid=0; req=0; seal=1;
    @(posedge clk); #1; @(negedge clk); seal=0;
    response(0,0,8'h03,1); finish(8,4,0);
    window_start(16'h0003); request(0); request(1);
    @(negedge clk); seal=1; @(posedge clk); #1; @(negedge clk); seal=0;
    finish_valid=1; #1; if(finish_ready) $fatal(1,"响应尚未完成时不应输出"); finish_valid=0;
    response(1,0,8'h03,1); response(0,0,8'h01,0); response(0,1,8'h01,1);
    finish(-5,-2,0);
    window_start(16'h0003); request(0);
    @(negedge clk); seal=1; @(posedge clk); #1; @(negedge clk); seal=0;
    response(0,0,8'h01,0); response(0,0,8'h01,1);
    repeat(2) @(negedge clk);
    if(!fault) $fatal(1,"重复覆盖未触发故障");
    finish(20,0,1);
    window_start(16'h0000);
    @(negedge clk); seal=1; @(posedge clk); #1; @(negedge clk); seal=0;
    finish(20,0,1);
    window_start(16'h0001); request(0);
    @(negedge clk); enable=0; flush=1;
    @(posedge clk); #1; if(busy || out_valid) $fatal(1,"清除未撤销窗口");
    @(negedge clk); flush=0; enable=1;
    $display("空间池化覆盖保护和完成器集成测试通过");
    $finish;
  end
endmodule
