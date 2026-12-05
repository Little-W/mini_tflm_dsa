`timescale 1ns/1ps
module tb_coalesce_compare;
  logic clk=0,rst_n=0,clear=0,input_s16=1,in_valid=0,in_last=0,in_error=0,out_ready=0;
  logic [3:0] in_col=0;
  logic signed [15:0] in_data[8];
  logic [7:0] in_mask=0;
  wire ready_a,valid_a,last_a,error_a,busy_a,ready_b,valid_b,last_b,error_b,busy_b;
  wire [3:0] col_a,col_b;
  wire [7:0] mask_a,mask_b;
  wire signed [15:0] data_a[8],data_b[8];
  logic [15:0] visited=0;
  int checks=0;
  int seed=32'h7458123;
  always #5 clk=~clk;
  s16_window_coalesce dut (.clk,.rst_n,.clear,.input_s16,.in_valid,.in_ready(ready_a),.in_col,
    .in_data,.in_mask,.in_last,.in_error,.out_valid(valid_a),.out_ready,.out_col(col_a),
    .out_data(data_a),.out_mask(mask_a),.out_last(last_a),.out_error(error_a),.busy(busy_a));
  s16_window_coalesce_reference reference (.clk,.rst_n,.clear,.input_s16,.in_valid,.in_ready(ready_b),.in_col,
    .in_data,.in_mask,.in_last,.in_error,.out_valid(valid_b),.out_ready,.out_col(col_b),
    .out_data(data_b),.out_mask(mask_b),.out_last(last_b),.out_error(error_b),.busy(busy_b));
  task automatic compare;
    checks++;
    if ({ready_a,valid_a,last_a,error_a,busy_a,col_a,mask_a} !==
        {ready_b,valid_b,last_b,error_b,busy_b,col_b,mask_b}) $fatal(1,"output control differs");
    if ({dut.count_q,dut.mask_q,dut.col_q,dut.final_q,dut.error_q} !==
        {reference.count_q,reference.mask_q,reference.col_q,reference.final_q,reference.error_q})
      $fatal(1,"internal control differs");
    for(int lane=0;lane<16;lane++)
      if (dut.data_q[lane] !== reference.data_q[lane]) $fatal(1,"data position %0d differs",lane);
    for(int lane=0;lane<8;lane++)
      if (data_a[lane] !== data_b[lane]) $fatal(1,"output data %0d differs",lane);
  endtask
  task automatic step;
    #1;compare();
    if (rst_n && !clear && input_s16 && in_valid && ready_b && !(valid_b && out_ready)) begin
      for (int lane=0;lane<8;lane++)
        if (lane<int'(reference.incoming_span) && int'(reference.count_q)+lane<16)
          visited[int'(reference.count_q)+lane]=1;
    end
    @(posedge clk);#1;compare();@(negedge clk);
  endtask
  initial begin
    for(int lane=0;lane<8;lane++) in_data[lane]=16'(lane+101);
    @(negedge clk);step();rst_n=1;step();
    for(int offset=0;offset<8;offset++) begin
      clear=1;in_valid=0;step();clear=0;out_ready=0;
      if(offset!=0) begin in_valid=1;in_mask=8'((1<<offset)-1);step();end
      in_valid=1;in_mask=8'hff;step();in_valid=0;step();
    end
`ifdef FOUR_STATE
    // 额外检查存储区末位置的寻址边界。
    force dut.count_q=5'd8;force reference.count_q=5'd8;
    force dut.in_ready=1'b1;force reference.in_ready=1'b1;
    in_valid=1;in_mask=8'hff;out_ready=0;step();
    release dut.count_q;release reference.count_q;
    release dut.in_ready;release reference.in_ready;
    in_valid=0;clear=1;step();clear=0;
    if(visited!==16'hffff) $fatal(1,"not all positions exercised: %h",visited);
`else
    if(visited!==16'h7fff) $fatal(1,"reachable positions incomplete: %h",visited);
`endif
    for(int n=0;n<5000;n++) begin
      if(n%211==0) begin rst_n=0;step();rst_n=1;end
      clear=(($random(seed)&31)==0);
      input_s16=(($random(seed)&7)!=0);
      in_valid=1'($random(seed));out_ready=1'($random(seed));
      in_last=(($random(seed)&15)==0);in_error=(($random(seed)&63)==0);
      in_mask=8'($random(seed));in_col=4'($random(seed));
      for(int lane=0;lane<8;lane++) in_data[lane]=16'($random(seed));
`ifdef FOUR_STATE
      if(n%101==0) in_mask[3]=1'bx;
      if(n%103==0) in_data[2]='z;
      if(n%107==0) in_last=1'bx;
      if(n%109==0) in_error=1'bz;
      if(n%113==0) in_valid=1'bx;
      if(n%127==0) out_ready=1'bz;
      if(n%131==0) input_s16=1'bx;
`endif
      step();
    end
    $display("COALESCE_COMPARE_PASS checks=%0d positions=%h",checks,visited);$finish;
  end
endmodule
