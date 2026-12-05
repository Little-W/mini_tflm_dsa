module s16_spatial_pool_control_tb;
  logic clk=0; always #5 clk=!clk;
  logic rst_n=0,enable=1,flush=0,task_active=1,global_pool=0,fallback;
  logic request=0,response=0,response_last=0,response_error=0,consume=0,consume_allow,task_error;
  logic [1:0] request_slot=0,response_slot=0,consume_slot=0;
  logic [31:0] request_position=0,response_column=0,consume_position=0;
  logic [15:0] request_active=0,finish_active=0;
  logic [7:0] response_mask=0;
  logic finish_start=0,finish_ready,average=1;
  logic [8:0] taps=2;
  logic [3:0] index;
  logic signed [31:0] acc[16];
  logic out_valid,out_ready=0,last,error,busy;
  logic signed [15:0] data;
  logic [4:0] out_tag;
  s16_spatial_pool_control dut (
    .clk(clk),.rst_n(rst_n),.i_enable(enable),.i_flush(flush),.i_task_active(task_active),
    .i_global_pool(global_pool),.o_software_fallback(fallback),
    .i_request_fire(request),.i_request_slot(request_slot),.i_request_position(request_position),
    .i_request_active(request_active),.i_response_fire(response),.i_response_slot(response_slot),
    .i_response_column(response_column),.i_response_mask(response_mask),.i_response_last(response_last),
    .i_response_error(response_error),.i_consume_fire(consume),.i_consume_slot(consume_slot),
    .i_consume_position(consume_position),.o_consume_allow(consume_allow),.o_task_error(task_error),
    .i_finish_start_valid(finish_start),.o_finish_start_ready(finish_ready),.i_finish_active(finish_active),
    .i_average(average),.i_valid_taps(taps),.i_activation_min(-16'sd100),.i_activation_max(16'sd100),
    .i_window_tag(1'b1),.o_acc_read_index(index),.i_acc_read_data(acc[index]),
    .o_valid(out_valid),.i_ready(out_ready),.o_data(data),.o_tag(out_tag),
    .o_last(last),.o_error(error),.o_busy(busy));
  task automatic request_window(input int slot,input int pos);
    @(negedge clk);request=1;request_slot=2'(slot);request_position=32'(pos);request_active=16'h000d;
    @(posedge clk);#1;@(negedge clk);request=0;
  endtask
  task automatic response_window(input int slot,input logic [7:0] bits);
    @(negedge clk);response=1;response_slot=2'(slot);response_mask=bits;response_last=1;
    @(posedge clk);#1;@(negedge clk);response=0;response_last=0;
  endtask
  task automatic consume_window(input int slot,input int pos);
    @(negedge clk);consume=1;consume_slot=2'(slot);consume_position=32'(pos);#1;
    if(!consume_allow) $fatal(1,"已完成槽位被拒绝");
    @(posedge clk);#1;@(negedge clk);consume=0;
  endtask
  task automatic start_finish(input logic [15:0] lanes,input bit mode);
    @(negedge clk);finish_active=lanes;average=mode;finish_start=1;#1;
    if(!finish_ready) $fatal(1,"完成阶段未准备");
    @(posedge clk);#1;@(negedge clk);finish_start=0;
  endtask
  task automatic take(input int channel,input int expected,input bit final_beat,input bit expect_error);
    while(!out_valid) @(negedge clk);
    repeat(2) begin
      if(out_tag!=={1'b1,4'(channel)} || data!==16'(expected) || last!==final_beat || error!==expect_error)
        $fatal(1,"输出结果、标签或保持错误");
      @(negedge clk);
    end
    out_ready=1;@(posedge clk);#1;@(negedge clk);out_ready=0;
  endtask
  initial begin
    for(int i=0;i<16;i++) acc[i]=0;
    acc[0]=5;acc[2]=-5;acc[3]=7;
    repeat(2) @(negedge clk);rst_n=1;
    request_window(0,100);request_window(1,101);
    response_window(1,8'h0d);response_window(0,8'h0d);
    consume_window(0,100);consume_window(1,101);
    start_finish(16'h000d,1);take(0,2,0,0);take(2,-2,0,0);take(3,4,1,0);
    start_finish(16'h000d,0);take(0,5,0,0);take(2,-5,0,0);take(3,7,1,0);
    start_finish(16'h0000,1);take(0,0,1,1);
    @(negedge clk);global_pool=1;#1;
    if(!fallback || finish_ready || consume_allow) $fatal(1,"全局池化未请求软件执行");
    @(negedge clk);global_pool=0;
    request_window(0,200);response_window(0,8'h01);
    repeat(2) @(negedge clk);
    if(!task_error || finish_ready) $fatal(1,"输入覆盖错误未阻止结果");
    @(negedge clk);flush=1;@(posedge clk);#1;@(negedge clk);flush=0;
    if(task_error) $fatal(1,"清除未撤销故障");
    $display("空间池化预取控制及通道完成测试通过");
    $finish;
  end
endmodule
