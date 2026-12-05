module s16_avg_pool_check #(parameter int MAX_TAPS = 256, CW = $clog2(MAX_TAPS+1)) (output bit done);
  logic clk = 0;
  always #5 clk = !clk;
  logic rst_n, enable, abort_req, in_valid, in_ready, out_valid, out_ready, busy, error;
  logic signed [31:0] sum;
  logic [CW-1:0] count;
  logic signed [15:0] amin, amax, data;
`ifdef PIPELINED
  localparam int EXPECTED_LATENCY = 35;
  s16_avg_pool_pipelined #(.p_max_taps(MAX_TAPS)) dut (
`else
  localparam int EXPECTED_LATENCY = 33;
  s16_avg_pool_divider #(.p_max_taps(MAX_TAPS)) dut (
`endif
    .clk(clk), .rst_n(rst_n), .i_enable(enable), .i_abort(abort_req),
    .i_valid(in_valid), .o_ready(in_ready), .i_sum(sum), .i_count(count),
    .i_activation_min(amin), .i_activation_max(amax), .o_valid(out_valid),
    .i_ready(out_ready), .o_busy(busy), .o_data(data), .o_error(error));

  task automatic transact(input int signed value, input int unsigned n,
                          input shortint signed lower, input shortint signed upper,
                          input bit pause_random);
    longint signed q, r, mag, rounded;
    bit expected_error;
    shortint signed expected;
    int elapsed;
    expected_error = (n == 0 || n > MAX_TAPS);
    expected = 0;
    if (!expected_error) begin
      q = longint'(value) / longint'(n);
      r = longint'(value) % longint'(n);
      mag = r < 0 ? -r : r;
      rounded = q;
      if ((mag > (n-mag)) || ((mag == (n-mag)) && ((q & 1) != 0)))
        rounded = q + (value < 0 ? -1 : 1);
      if (rounded < lower) rounded = lower;
      if (rounded > upper) rounded = upper;
      expected = 16'(rounded);
    end
    @(negedge clk);
    enable=1; abort_req=0; in_valid=1; out_ready=0;
    sum=value; count=CW'(n); amin=lower; amax=upper;
    if (!in_ready) #1;
    if (!in_ready) $fatal(1, "输入未准备 MAX_TAPS=%0d", MAX_TAPS);
    @(posedge clk); #1;
    @(negedge clk); in_valid=0;
    elapsed=0;
    while (!out_valid) begin
      enable = pause_random ? ($urandom_range(0,3) != 0) : 1;
      @(posedge clk); #1; elapsed++;
      if (elapsed > 1000) $fatal(1, "除法等待超时");
      @(negedge clk);
    end
    if (!pause_random && !expected_error && elapsed != EXPECTED_LATENCY)
      $fatal(1, "无暂停延迟错误 %0d", elapsed);
    if (error !== expected_error || data !== expected)
      $fatal(1, "结果错误 value=%0d count=%0d expected=%0d got=%0d error=%b", value,n,expected,data,error);
    for (int stall=0;stall<3;stall++) begin
      enable=1'(stall%2); out_ready=0;
      @(posedge clk); #1;
      if (!out_valid || error !== expected_error || data !== expected) $fatal(1, "结果停顿时发生变化");
      @(negedge clk);
    end
    enable=0; out_ready=1;
    @(posedge clk); #1;
    if (out_valid || busy) $fatal(1, "结果接收后未回到空闲");
    @(negedge clk); out_ready=0; enable=1;
  endtask

  initial begin
    done=0; rst_n=0; enable=1; abort_req=0; in_valid=0; out_ready=0;
    sum=0; count=0; amin=-32768; amax=32767;
    repeat(2) @(negedge clk); rst_n=1;
    transact(0,0,-32768,32767,0);
    if (MAX_TAPS==256) transact(17,257,-32768,32767,0);
    transact(32'sh80000000,1,-32768,32767,0);
    transact(32'sh7fffffff,1,-32768,32767,0);
    transact(-7,2,-32768,32767,0);
    transact(-5,2,-32768,32767,0);
    transact(7,2,-32768,32767,0);
    transact(5,2,-32768,32767,0);
    for (int n=1;n<=256;n++) begin
      transact(32767*n,n,-32768,32767,0);
      transact(-32768*n,n,-20000,20000,1);
    end
    for (int i=0;i<2000;i++) begin
      int signed random_sum;
      int unsigned random_count;
      shortint signed low, high;
      random_sum = $signed($urandom);
      random_count = $urandom_range(1,MAX_TAPS);
      low = -16'sd20000; high = 16'sd19000;
      transact(random_sum,random_count,low,high,1);
    end
    // 撤销和复位在暂停状态下仍然清除正在处理的请求。
    @(negedge clk); sum=12345; count=3; in_valid=1; enable=1;
    @(posedge clk); #1; @(negedge clk); in_valid=0; enable=0; abort_req=1;
    @(posedge clk); #1; if (busy || out_valid) $fatal(1, "撤销未清除请求");
    @(negedge clk); abort_req=0; enable=1; in_valid=1;
    @(posedge clk); #1; @(negedge clk); in_valid=0; enable=0; rst_n=0;
    #1; if (busy || out_valid) $fatal(1, "复位未清除请求");
    @(negedge clk); rst_n=1; enable=1;
    transact(42,7,-32768,32767,0);
    @(negedge clk); count=0; in_valid=1; out_ready=0;
    @(posedge clk); #1; if (!out_valid || !error) $fatal(1, "空窗口未返回错误");
    @(negedge clk); in_valid=0; enable=0; abort_req=1;
    #1; if (out_valid) $fatal(1, "撤销期间仍显示有效结果");
    @(posedge clk); #1; if (busy) $fatal(1, "撤销未清除待接收结果");
    @(negedge clk); abort_req=0; enable=1; in_valid=1;
    @(posedge clk); #1; if (!out_valid) $fatal(1, "空窗口结果未产生");
    @(negedge clk); in_valid=0; rst_n=0;
    #1; if (out_valid || busy) $fatal(1, "复位未清除待接收结果");
    @(negedge clk); rst_n=1;
    transact(-42,7,-32768,32767,0);
    done=1;
  end
endmodule

module s16_avg_pool_tb;
  wire [1:0] done;
  s16_avg_pool_check #(256) c0(done[0]);
  s16_avg_pool_check #(65535) c1(done[1]);
  initial begin
    wait (&done);
    $display("INT16 平均池化除法、舍入、限幅和握手测试通过");
    $finish;
  end
endmodule
