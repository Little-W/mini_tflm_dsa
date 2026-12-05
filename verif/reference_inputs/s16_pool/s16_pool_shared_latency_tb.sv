module s16_pool_shared_latency_tb #(parameter int DIVIDERS=4);
  logic clk=0;
  always #5 clk=!clk;
  logic rst_n=0, enable=1, flush=0, valid=0, ready, average, out_valid, busy, error;
  logic signed [31:0] value;
  logic signed [15:0] data;
  logic [4:0] tag, out_tag;
  int cycle=0, sent=0, received=0, first_accept, first_output, last_output;
  s16_pool_shared_finish #(.p_dividers(DIVIDERS)) dut (
    .clk(clk),.rst_n(rst_n),.i_enable(enable),.i_flush(flush),.i_valid(valid),.o_ready(ready),
    .i_average(average),.i_value(value),.i_valid_taps(9'd4),
    .i_activation_min(-16'sd32768),.i_activation_max(16'sd32767),.i_tag(tag),
    .o_valid(out_valid),.i_ready(1'b1),.o_busy(busy),.o_data(data),.o_tag(out_tag),.o_error(error));
  always @(posedge clk) begin
    cycle++;
    if(valid && ready) begin
      if(sent==0) first_accept=cycle;
      sent++;
    end
    if(out_valid) begin
      if(received==0) first_output=cycle;
      if(error || out_tag!==5'(received) || data!==16'(received)) $fatal(1,"结果或次序错误");
      received++;
      if(received==16) last_output=cycle;
    end
  end
  task automatic run_batch(input bit mode);
    sent=0; received=0;
    @(negedge clk); average=mode;
    while(received<16) begin
      valid=(sent<16); tag=5'(sent); value=mode ? 32'(sent*4) : 32'(sent);
      @(negedge clk);
    end
    valid=0;
    $display("SHARED_POOL_LATENCY units=%0d average=%0d first=%0d last=%0d",DIVIDERS,mode,
             first_output-first_accept,last_output-first_accept);
  endtask
  initial begin
    repeat(2) @(negedge clk); rst_n=1;
    run_batch(0); run_batch(1);
    @(negedge clk); average=1; value=8; valid=1; tag=0;
    @(negedge clk); average=0; value=2; tag=1;
    #1; if(ready) $fatal(1,"在途任务时模式切换未阻止");
    flush=1; #1; if(out_valid) $fatal(1,"清除时输出仍有效");
    @(posedge clk); #1; if(busy) $fatal(1,"清除未撤销在途任务");
    @(negedge clk); flush=0; valid=0;
    $display("共享池化模式互斥与清除通过");
    $finish;
  end
endmodule
