`timescale 1ns/1ps
module s16_dw_issue_control_tb;
  logic clk=0,rst_n=0,initialize=0,active=0,candidate=0,finish=0,pending=0,backend_ready=0;
  logic initialized=1,execute=1,in_bounds=1,group_last=1;
  logic [1023:0] bias;
  logic [4:0] base;
  logic [7:0] mask;
  logic [127:0] activation;
  logic [63:0] weight;
  wire issue_ready,issue_fire,tap_advance,snapshot_valid,snapshot_fire,overflow;
  wire [1023:0] snapshot;
  always #5 clk=~clk;
  s16_dw_issue_control control (.i_s16_active(active),.i_issue_candidate(candidate),.i_issue_ready(issue_ready),
    .i_initialized(initialized),.i_execute(execute),.i_tap_in_bounds(in_bounds),.i_group_last(group_last),
    .i_finish(finish),.i_snapshot_pending(pending),.i_snapshot_valid(snapshot_valid),.i_backend_ready(backend_ready),
    .i_accum_error(overflow),.o_issue_fire(issue_fire),.o_tap_advance(tap_advance),.o_snapshot_fire(snapshot_fire));
  s16_dw_vector_accum_grouped accumulator (.clk(clk),.rst_n(rst_n),.i_flush(1'b0),.i_initialize(initialize),.i_bias(bias),
    .i_issue_valid(issue_fire && active),.o_issue_ready(issue_ready),.i_issue_base(base),.i_issue_mask(mask),
    .i_activation(activation),.i_weight(weight),.i_snapshot_request(active && finish && !pending),
    .o_snapshot_valid(snapshot_valid),.i_snapshot_ready(backend_ready && !overflow),.o_snapshot_data(snapshot),
    .o_pending(),.o_snapshot_overflow(overflow));
  initial begin
    bias=0;base=0;mask='1;activation=0;weight=0;
    repeat(2) @(negedge clk);rst_n=1;
    // 八位任务完全保留原发射与快照条件。
    candidate=1;finish=1;pending=0;backend_ready=0;#1;
    if (!issue_fire || !snapshot_fire) $fatal(1,"S8 conditions changed");
    candidate=0;finish=0;active=1;initialize=1;
    initialized=0;in_bounds=0;#1;
    if(tap_advance || issue_fire || snapshot_fire) $fatal(1,"Advanced before bias was ready");
    for(int c=0;c<16;c++) bias[64*c+:64]=64'(c);
    @(negedge clk);initialize=0;initialized=1;in_bounds=1;
    for(int group=0;group<2;group++) begin
      base=5'(group*8);candidate=1;
      for(int lane=0;lane<8;lane++) begin activation[16*lane+:16]=16'(lane+1);weight[8*lane+:8]=8'd2;end
      #1;if(!issue_fire) $fatal(1,"S16 issue not accepted");
      @(negedge clk);
    end
    candidate=0;finish=1;backend_ready=0;#1;
    if(snapshot_valid || snapshot_fire) $fatal(1,"Snapshot asserted while accumulator still pending");
    @(negedge clk);#1;
    if(!snapshot_valid || snapshot_fire) $fatal(1,"Snapshot did not wait for backend");
    for(int c=0;c<16;c++) if(snapshot[64*c+:64]!==64'(c+2*(c%8+1))) $fatal(1,"Snapshot value mismatch");
    repeat(4) begin @(negedge clk);#1;if(!snapshot_valid || snapshot_fire) $fatal(1,"Snapshot not held");end
    backend_ready=1;#1;if(!snapshot_fire) $fatal(1,"Snapshot not accepted");
    @(negedge clk);pending=1;#1;if(snapshot_fire) $fatal(1,"Duplicate snapshot");
    finish=0;pending=0;backend_ready=0;
    $display("PASS actual DW handshake logic, S8 path, S16 groups and backend stalls");$finish;
  end
endmodule
