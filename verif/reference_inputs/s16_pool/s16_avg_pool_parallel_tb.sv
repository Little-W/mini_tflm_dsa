module s16_parallel_check #(parameter int LANES=4)(output bit done);
  logic clk=0;
  always #5 clk=!clk;
  logic rst_n, enable, abort_req, valid, ready, out_valid, out_ready, busy, error;
  logic signed [31:0] sum;
  logic [8:0] count;
  logic signed [15:0] data;
  shortint signed expected [20000];
  bit expected_error [20000];
  int head=0, tail=0, accepted=0, returned=0, cancelled=0;
  bit input_accepted, stalled;
  logic signed [15:0] held_data;
  logic held_error;
  s16_avg_pool_parallel #(.p_lanes(LANES)) dut (
    .clk(clk),.rst_n(rst_n),.i_enable(enable),.i_abort(abort_req),
    .i_valid(valid),.o_ready(ready),.i_sum(sum),.i_count(count),
    .i_activation_min(-16'sd20000),.i_activation_max(16'sd19000),
    .o_valid(out_valid),.i_ready(out_ready),.o_busy(busy),.o_data(data),.o_error(error));

  function automatic shortint signed reference_value(input int signed value, input int unsigned n);
    longint signed q, r, magnitude, rounded;
    if (n==0) return 0;
    q=longint'(value)/longint'(n); r=longint'(value)%longint'(n);
    magnitude=r<0 ? -r : r;
    rounded=q;
    if ((magnitude>n-magnitude) || ((magnitude==n-magnitude) && ((q&1)!=0)))
      rounded=q+(value<0 ? -1 : 1);
    if (rounded < -20000) rounded=-20000;
    if (rounded > 19000) rounded=19000;
    return 16'(rounded);
  endfunction

  always @(posedge clk) begin
    input_accepted=0;
    if (!rst_n || abort_req) begin
      cancelled += tail-head;
      head=tail;
      stalled=0;
    end else begin
      if (stalled && (!out_valid || data !== held_data || error !== held_error))
        $fatal(1,"输出停顿期间发生变化 lanes=%0d",LANES);
      stalled=out_valid && !out_ready;
      held_data=data; held_error=error;
      if (out_valid && out_ready) begin
        if (head==tail) $fatal(1,"输出次序错误 lanes=%0d",LANES);
        if (error !== expected_error[head] || data !== expected[head])
          $fatal(1,"结果错误 lanes=%0d index=%0d",LANES,head);
        head++; returned++;
      end
      if (valid && ready) begin
        expected_error[tail]=(count==0 || count>256);
        expected[tail]=expected_error[tail] ? 0 : reference_value(sum,32'(count));
        tail++; accepted++; input_accepted=1;
      end
    end
  end

  initial begin
    done=0; rst_n=0; enable=1; abort_req=0; valid=0; out_ready=0; sum=0; count=0;
    repeat (3) @(negedge clk); rst_n=1;
    for (int cycle=0;cycle<12000;cycle++) begin
      @(negedge clk);
      if (input_accepted) valid=0;
      enable=($urandom_range(0,7)!=0);
      out_ready=($urandom_range(0,3)!=0);
      abort_req=(cycle%1501==1500);
      if (abort_req) valid=0;
      else if (!valid && $urandom_range(0,3)!=0) begin
        valid=1; sum=$signed($urandom); count=9'($urandom_range(0,257));
      end
    end
    @(negedge clk); valid=0; enable=1; abort_req=0; out_ready=1;
    for (int cycle=0;cycle<500 && head!=tail;cycle++) @(negedge clk);
    if (head!=tail || busy || returned<20 || accepted!=returned+cancelled)
      $fatal(1,"排空或计数错误 lanes=%0d accepted=%0d returned=%0d cancelled=%0d",LANES,accepted,returned,cancelled);
    $display("%0d 个池化单元：接收 %0d，返回 %0d，撤销 %0d",LANES,accepted,returned,cancelled);
    done=1;
  end
endmodule

module s16_avg_pool_parallel_tb;
  wire [2:0] done;
  s16_parallel_check #(1) c0(done[0]);
  s16_parallel_check #(3) c1(done[1]);
  s16_parallel_check #(4) c2(done[2]);
  initial begin
    wait (&done);
    $display("多单元有序输出、暂停和撤销测试通过");
    $finish;
  end
endmodule
