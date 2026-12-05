module s16_prefetch_exhaustive_tb;
  logic clk=0; always #5 clk=!clk;
  logic rst_n=0,flush=0,req=0,rsp=0,last=0,consume=0;
  logic [1:0] active,mask;
  logic [31:0] position;
  logic consume_ok,fault;
  int cases=0;
  s16_prefetch_coverage #(.p_channels(2),.p_lanes(2),.p_slots(1)) dut (
    .clk(clk),.rst_n(rst_n),.i_flush(flush),.i_request_fire(req),.i_request_slot(1'b0),
    .i_request_position(position),.i_active(active),.i_response_fire(rsp),.i_response_slot(1'b0),
    .i_response_column(32'd0),.i_response_mask(mask),.i_response_last(last),.i_response_error(1'b0),
    .i_consume_fire(consume),.i_consume_slot(1'b0),.i_consume_position(position),
    .o_consume_ok(consume_ok),.o_fault(fault));
  initial begin
    active=0;mask=0;position=0;
    repeat(2) @(negedge clk);rst_n=1;
    for(int a=1;a<4;a++) for(int first=0;first<4;first++) for(int second=0;second<4;second++) begin
      bit ok;
      ok=((first & second)==0 && (first | second)==a);
      @(negedge clk);flush=1;@(posedge clk);#1;@(negedge clk);flush=0;
      active=2'(a);position=32'(cases);req=1;
      @(posedge clk);#1;@(negedge clk);req=0;rsp=1;mask=2'(first);last=0;
      @(posedge clk);#1;@(negedge clk);mask=2'(second);last=1;
      @(posedge clk);#1;@(negedge clk);rsp=0;last=0;
      @(posedge clk);#1;@(negedge clk);consume=1;#1;
      if(consume_ok!==ok) $fatal(1,"覆盖情况错误 active=%d first=%d second=%d",a,first,second);
      @(posedge clk);#1;@(negedge clk);consume=0;cases++;
    end
    $display("两通道双响应全部 %0d 种覆盖情况通过",cases);
    $finish;
  end
endmodule
