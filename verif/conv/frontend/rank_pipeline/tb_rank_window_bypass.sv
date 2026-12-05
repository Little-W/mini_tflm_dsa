`timescale 1ns/1ps
module tb_rank_window_bypass;
  localparam int WIDTH=163;
  logic clk=0,rst_n=0,bypass=1,in_valid=0,in_ready,out_valid,out_ready=1;
  logic [WIDTH-1:0] in_data='0,out_data;
  logic [WIDTH-1:0] expected[512],held_data,reference_data;
  logic legacy_ready,legacy_valid,legacy_reference_ready,legacy_reference_valid=0;
  logic [WIDTH-1:0] legacy_data,legacy_reference_data;
  bit reference_valid=0;
  int head=0,tail=0,accepted=0,delivered=0,discarded=0,checks=0;
  bit stalled=0,last_fire=0;
  logic [31:0] rng=32'hac4d1237;
  always #5 clk=~clk;
  conv_im2col_rank_stage #(.p_width(WIDTH)) dut(.i_clk(clk),.i_rst_n(rst_n),.i_bypass(bypass),
    .i_valid(in_valid),.i_ready(out_ready),.i_data(in_data),.o_ready(in_ready),.o_valid(out_valid),.o_data(out_data));
  conv_im2col_rank_stage #(.p_width(WIDTH)) legacy_dut(.i_clk(clk),.i_rst_n(rst_n),.i_bypass(1'b0),
    .i_valid(in_valid),.i_ready(out_ready),.i_data(in_data),.o_ready(legacy_ready),
    .o_valid(legacy_valid),.o_data(legacy_data));
  assign legacy_reference_ready=!legacy_reference_valid || out_ready;
  always @(posedge clk or negedge rst_n) begin
    if(!rst_n) legacy_reference_valid<=0;
    else if(legacy_reference_ready) legacy_reference_valid<=in_valid;
  end
  always @(posedge clk) if(legacy_reference_ready && in_valid) legacy_reference_data<=in_data;
  function automatic logic [WIDTH-1:0] payload(input int number);
    return {32'(number),32'(~number),32'(number*3),32'(number*17),32'(number*29),3'(number)};
  endfunction
  always @(posedge clk) begin
    if(!rst_n) begin
      if(in_valid && in_ready) begin reference_data=in_data;reference_valid=1;end
      discarded+=tail-head;head=0;tail=0;stalled=0;last_fire=0;
    end
    else begin
      if(out_valid !== ((tail>head) || (bypass && in_valid)) ||
         in_ready !== ((tail==head) || out_ready)) $fatal(1,"cycle-level handshake mismatch");
      if(tail>head) begin
        if(out_data!==expected[head]) $fatal(1,"cycle-level saved payload mismatch");
      end else if(bypass && in_valid) begin
        if(out_data!==in_data) $fatal(1,"cycle-level direct payload mismatch");
      end else if(reference_valid && out_data!==reference_data)
        $fatal(1,"cycle-level idle payload mismatch");
      if(stalled && (!out_valid || out_data!==held_data)) $fatal(1,"stalled request changed");
      stalled=out_valid && !out_ready;
      if(stalled) held_data=out_data;
      last_fire=in_valid && in_ready;
      if(last_fire) begin reference_data=in_data;reference_valid=1;end
      // 空缓冲透明发送时，接收和输出可能属于同一时钟边沿。
      if(last_fire) begin expected[tail]=in_data;tail++;accepted++;end
      if(out_valid && out_ready) begin
        if(head==tail || out_data!==expected[head]) $fatal(1,"request order or payload mismatch");
        head++;delivered++;
      end
      if(tail-head>1) $fatal(1,"request capacity exceeded");
    end
  end
  task automatic check(input bit condition,input string message);
    checks++;if(!condition) $fatal(1,"%s",message);
  endtask
  always @(negedge clk) begin
    #2;
    if(legacy_ready!==legacy_reference_ready || legacy_valid!==legacy_reference_valid ||
       legacy_data!==legacy_reference_data) $fatal(1,"non-window stage differs from its registered reference");
    if(reference_valid && !out_valid && out_data!==reference_data)
      $fatal(1,"idle output did not retain the last accepted input");
  end
  initial begin
    repeat(2) @(negedge clk);rst_n=1;
    check(in_ready && !out_valid,"empty stage");
    in_valid=1;in_data=payload(1);
    #1;check(out_valid && out_data===in_data && in_ready,"window pass-through");
    @(negedge clk);in_valid=0;
    #1;
    check(accepted==1 && delivered==1 && !out_valid && out_data===payload(1),"direct transfer accounting");
`ifdef FOUR_STATE_CHECK
    in_data='x;
    #1;check(out_data===payload(1),"idle unknown input affected retained output");
    in_data='z;
    #1;check(out_data===payload(1),"idle high-impedance input affected retained output");
`endif
    // 暂停时保存请求，随后在同拍发送旧项并保存新项。
    out_ready=0;in_valid=1;in_data=payload(2);
    #1;check(out_valid && in_ready && out_data===in_data,"first stalled input");
    @(negedge clk);in_data=payload(3);
    #1;check(!in_ready && out_valid && out_data===payload(2),"saved request under stall");
    bypass=0;
    @(negedge clk);bypass=1;
    repeat(3) @(negedge clk);
    out_ready=1;
    @(negedge clk);in_valid=0;
    #1;check(out_valid && out_data===payload(3),"same-cycle replacement");
    @(negedge clk);
    check(!out_valid && head==tail,"drain after replacement");
    // 上游撤销尚未呈现的请求后，已有请求仍保持有效。
    out_ready=0;in_valid=1;in_data=payload(4);
    @(negedge clk);in_valid=0;
    #1;check(out_valid && out_data===payload(4),"cancelled next input changed saved item");
    out_ready=1;@(negedge clk);
    check(!out_valid && head==tail,"drain after cancellation");
    // 非窗口模式继续采用单周期寄存传递。
    bypass=0;in_valid=1;in_data=payload(5);
    #1;check(!out_valid && in_ready && out_data===payload(4),"registered mode input");
    @(negedge clk);in_valid=0;
    #1;check(out_valid && out_data===payload(5),"registered mode output");
    @(negedge clk);check(!out_valid && head==tail,"registered mode drain");
    bypass=1;
    for(int i=0;i<128;i++) begin
      rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
      if(!in_valid || last_fire) begin in_valid=rng[0];in_data=payload(10+i);end
      out_ready=rng[3];
      @(negedge clk);
    end
    out_ready=1;
    while(in_valid && !last_fire) @(negedge clk);
    in_valid=0;
    while(out_valid) @(negedge clk);
    check(head==tail,"random traffic drain");
    out_ready=0;in_valid=1;in_data=payload(200);
    @(negedge clk);rst_n=0;in_valid=0;
    #1;check(!out_valid,"reset clears saved request");
    in_valid=1;in_data=payload(201);
    #1;check(!out_valid && in_ready && out_data===payload(200),"reset blocks direct response");
    @(negedge clk);rst_n=1;out_ready=1;
    in_valid=0;
    #1;check(!out_valid && out_data===payload(201),"reset retains accepted data without validity");
    check(accepted==delivered+discarded && discarded==1,"reset accounting");
    $display("RANK_WINDOW_BYPASS_PASS checks=%0d accepted=%0d delivered=%0d discarded=%0d",checks,accepted,delivered,discarded);
    $finish;
  end
  initial begin #100000;$fatal(1,"rank bypass timeout");end
endmodule
