`timescale 1ns/1ps
module pool_release_compare_tb;
  logic clk=0, rst_n=0, depthwise=0, vector_s16=0, avg_pool=0, max_pool=0;
  logic execute=0, window_fault=0, in_bounds=0, input_ready=0, weight_ready=0;
  logic issue_ready=0, initialized=0, group_last=0, finish=0, snapshot_pending=0;
  logic snapshot_valid=0, backend_ready=0, accum_error=0;
  logic slot_available=0, reserved=0, idle_ready=0, same_bank=0, req_ready=0;
  logic abort_task=0, rsp_fire=0, rsp_last=0;
  logic [4:0] accepted_ref=0, accepted_dut=0;
  logic [31:0] seed=32'hd54317ac;
  wire dw_active=depthwise && vector_s16;
  wire pool_active=!depthwise && (avg_pool || max_pool) && vector_s16;
  wire candidate=execute && !window_fault && in_bounds && input_ready && weight_ready;
  wire issue_fire, tap, snapshot, reference_valid, candidate_valid;
  wire idle=slot_available && !window_fault && !reserved && (depthwise || !idle_ready);
  wire release_enabled=slot_available && !window_fault && !reserved && group_last && same_bank;
  always #5 clk=~clk;
  s16_dw_issue_control issue(.i_s16_active(dw_active),.i_issue_candidate(candidate),
    .i_issue_ready(issue_ready),.i_initialized(initialized),.i_execute(execute),
    .i_tap_in_bounds(in_bounds),.i_group_last(group_last),.i_finish(finish),
    .i_snapshot_pending(snapshot_pending),.i_snapshot_valid(snapshot_valid),
    .i_backend_ready(backend_ready),.i_accum_error(accum_error),.o_issue_fire(issue_fire),
    .o_tap_advance(tap),.o_snapshot_fire(snapshot));
  vector_window_request_qualify original(.i_idle(idle),.i_release_enabled(release_enabled),
    .i_release(issue_fire),.o_valid(reference_valid));
  pool_release_candidate altered(.i_pool_active(pool_active),.i_issue_candidate(candidate),
    .i_issue_fire(issue_fire),.i_idle(idle),.i_release_enabled(release_enabled),.o_valid(candidate_valid));
  always @(posedge clk) begin
    if (!rst_n || abort_task) begin accepted_ref<=0;accepted_dut<=0;end
    else begin
      if (reference_valid && req_ready) accepted_ref<=accepted_ref+1'b1;
      if (candidate_valid && req_ready) accepted_dut<=accepted_dut+1'b1;
    end
  end
  initial begin
    repeat(2) @(negedge clk);rst_n=1;
    for (int n=0;n<50000;n++) begin
      case (n%6)
        0: begin depthwise=1;vector_s16=0;avg_pool=0;max_pool=0;end
        1: begin depthwise=1;vector_s16=1;avg_pool=0;max_pool=0;end
        2: begin depthwise=0;vector_s16=0;avg_pool=1;max_pool=0;end
        3: begin depthwise=0;vector_s16=0;avg_pool=0;max_pool=1;end
        4: begin depthwise=0;vector_s16=1;avg_pool=1;max_pool=0;end
        5: begin depthwise=0;vector_s16=1;avg_pool=0;max_pool=1;end
      endcase
      {execute,window_fault,in_bounds,input_ready,weight_ready,issue_ready,initialized,group_last}=8'($random(seed));
      {finish,snapshot_pending,snapshot_valid,backend_ready,accum_error,slot_available,reserved,idle_ready}=8'($random(seed));
      {same_bank,req_ready,rsp_fire,rsp_last}=4'($random(seed));
      rst_n=(n%991!=0);abort_task=(n%359==0);
      #1;
      if(reference_valid !== candidate_valid) $fatal(1,"valid mismatch %0d",n);
      if(pool_active===1'b1 && issue_fire !== candidate) $fatal(1,"pool invariant %0d",n);
      @(posedge clk);#1;
      if(accepted_ref !== accepted_dut) $fatal(1,"accept mismatch %0d",n);
      @(negedge clk);
    end
    $display("POOL RELEASE PASS cycles=50000 modes=6");$finish;
  end
endmodule
