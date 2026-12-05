`timescale 1ns/1ps
module tb_window_response_fifo2;
  localparam int WIDTH=175;
  logic clk=0,rst_n=0,clear=0,in_valid=0,in_ready,out_valid,out_ready=0,busy;
  logic [WIDTH-1:0] in_data='0,out_data;
  logic [WIDTH-1:0] expected[512],stalled_data;
  int head=0,tail=0,accepted=0,delivered=0,discarded=0,checks=0;
  bit stalled=0,last_input_fire=0;
  logic [31:0] rng=32'h31415926;
  always #5 clk=~clk;
  window_response_fifo2 #(.p_width(WIDTH)) dut(.i_clk(clk),.i_rst_n(rst_n),.i_clear(clear),
    .i_valid(in_valid),.o_ready(in_ready),.i_data(in_data),.o_valid(out_valid),
    .i_ready(out_ready),.o_data(out_data),.o_busy(busy));
  function automatic logic [WIDTH-1:0] payload(input int number);
    return {2'(number),32'(number*17),128'(number*107),8'(number),1'(number&1),1'((number>>1)&1),3'(number)};
  endfunction
  always @(posedge clk) begin
    if(!rst_n || clear) begin discarded+=tail-head;head=0;tail=0;stalled=0;last_input_fire=0;end
    else begin
      if(busy!==(tail!=head)) $fatal(1,"response occupancy flag mismatch");
      if(stalled && (!out_valid || out_data!==stalled_data)) $fatal(1,"stalled response changed");
      stalled=out_valid && !out_ready;
      if(stalled) stalled_data=out_data;
      if(out_valid && out_ready) begin
        if(head==tail || out_data!==expected[head]) $fatal(1,"response order or payload mismatch");
        head++;delivered++;
      end
      last_input_fire=in_valid && in_ready;
      if(last_input_fire) begin expected[tail]=in_data;tail++;accepted++;end
      if(tail-head>2) $fatal(1,"response capacity exceeded");
    end
  end
  task automatic check(input bit cond,input string message);
    checks++;if(!cond) $fatal(1,"%s",message);
  endtask
  initial begin
    repeat(2) @(negedge clk);rst_n=1;
    check(in_ready && !out_valid && !busy,"empty response buffer");
    in_valid=1;in_data=payload(1);
    @(negedge clk);in_data=payload(2);
    @(negedge clk);in_data=payload(3);
    #1;check(!in_ready && out_valid && busy && out_data===payload(1),"full response buffer");
    out_ready=1;
    @(negedge clk);
    #1;check(in_ready && out_data===payload(2),"full buffer recovery");
    @(negedge clk);in_valid=0;
    #1;check(out_valid && out_data===payload(3),"simultaneous receive and send");
    @(negedge clk);
    #1;check(!out_valid && !busy,"drained response buffer");

    // 连续有效和连续就绪时，每周期传递一个完整响应。
    for(int i=0;i<40;i++) begin
      in_valid=1;out_ready=1;in_data=payload(10+i);
      #1;check(in_ready,"continuous input throughput");
      @(negedge clk);
    end
    in_valid=0;
    @(negedge clk);
    check(!out_valid && tail==head,"continuous output drain");

    // 数据和标志共同经历随机停顿；清空仅在队列空闲时进行。
    for(int i=0;i<120;i++) begin
      rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
      if(!in_valid || last_input_fire) begin in_valid=rng[0];in_data=payload(100+i);end
      out_ready=rng[4];
      @(negedge clk);
    end
    out_ready=1;
    while(in_valid && !last_input_fire) @(negedge clk);
    in_valid=0;
    while(out_valid) @(negedge clk);
    #1;check(!busy && head==tail,"random traffic drain");
    clear=1;@(negedge clk);clear=0;
    #1;check(!busy && !out_valid && in_ready,"configuration clear");
    out_ready=0;in_valid=1;in_data=payload(250);
    @(negedge clk);in_data=payload(251);
    @(negedge clk);rst_n=0;in_valid=0;
    #1;check(!busy && !out_valid,"reset clears pending responses");
    @(negedge clk);rst_n=1;
    check(in_ready && !out_valid,"reset recovery");
    check(discarded==2 && accepted==delivered+discarded,"reset response accounting");
    $display("WINDOW_FIFO_PASS checks=%0d accepted=%0d delivered=%0d discarded=%0d",checks,accepted,delivered,discarded);
    $finish;
  end
  initial begin #100000;$fatal(1,"response buffer timeout");end
endmodule
