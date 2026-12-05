module tflm_vectors_tb;
  logic clk=0;
  always #5 clk=!clk;
  logic rst_n=0, enable=1, valid=0, ready_in, valid_out, ready_out=0, busy, error;
  logic signed [31:0] sum;
  logic [15:0] count;
  logic signed [15:0] amin, amax, data;
  int fd, rc, value, n, lower, upper, expected, expected_error, total;
  string filename;
`ifdef PIPELINED
  s16_avg_pool_pipelined #(.p_max_taps(65535)) dut (
`else
  s16_avg_pool_divider #(.p_max_taps(65535)) dut (
`endif
    .clk(clk), .rst_n(rst_n), .i_enable(enable), .i_abort(1'b0),
    .i_valid(valid), .o_ready(ready_in), .i_sum(sum), .i_count(count),
    .i_activation_min(amin), .i_activation_max(amax), .o_valid(valid_out),
    .i_ready(ready_out), .o_busy(busy), .o_data(data), .o_error(error));
  initial begin
    if (!$value$plusargs("VECTORS=%s", filename)) $fatal(1, "缺少测试向量");
    fd=$fopen(filename,"r"); if (!fd) $fatal(1, "无法读取测试向量");
    repeat(2) @(negedge clk); rst_n=1; total=0;
    while (!$feof(fd)) begin
      rc=$fscanf(fd,"%d %d %d %d %d %d\n",value,n,lower,upper,expected,expected_error);
      if (rc==6) begin
        @(negedge clk); sum=value; count=16'(n); amin=16'(lower); amax=16'(upper); valid=1;
        if (!ready_in) $fatal(1, "输入未准备");
        @(posedge clk); #1; @(negedge clk); valid=0;
        while (!valid_out) @(negedge clk);
        if (error !== 1'(expected_error) || (!error && data !== 16'(expected)))
          $fatal(1, "TFLM 比较失败 sum=%0d count=%0d expected=%0d actual=%0d", value,n,expected,data);
        ready_out=1; @(posedge clk); #1; @(negedge clk); ready_out=0;
        total++;
      end else if (rc!=-1) $fatal(1, "测试向量格式错误");
    end
    if (total!=1200) $fatal(1, "测试向量数量错误");
    $display("实际 TFLM AveragePool 的 %0d 组结果比较通过", total);
    $finish;
  end
endmodule
