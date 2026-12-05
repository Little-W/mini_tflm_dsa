`timescale 1ns/1ps
module tb_candidate_hint;
  logic clk=0,rst_n=0;
  always #5 clk=~clk;
  logic cancel=0,context_change=0,offer=0,next_in_group=0,next_group_valid=0,im2col=1;
  logic [31:0] next_group_p0=0,next_group_q0=0,current_p0=0,current_q0=0;
  logic [15:0] config_id=0,hint_id,hint_config,final_id,final_config,cancel_id,cancel_config;
  logic hint_valid,hint_ready=0,hint_ready_early=0,actual_valid=0,actual_im2col=1;
  logic [31:0] hint_p0,hint_q0,actual_p0=0,actual_q0=0,actual_rows=0,actual_cols=0,actual_group=0;
  logic [15:0] actual_config=0;
  logic [4:0] actual_slot=0,final_slot;
  logic final_valid,final_ready=0,cancel_all,cancel_valid;
  logic [31:0] final_p0,final_q0,final_rows,final_cols,final_group;
  integer checks=0;

  ia_candidate_hint #(.p_size(16),.p_slot_width(5)) dut (
    .clk,.rst_n,.i_cancel(cancel),.i_context_change(context_change),.i_offer(offer),
    .i_next_in_group(next_in_group),.i_next_group_valid(next_group_valid),
    .i_next_group_p0(next_group_p0),.i_next_group_q0(next_group_q0),.i_im2col(im2col),
    .i_config_id(config_id),.i_current_p0(current_p0),.i_current_q0(current_q0),
    .o_hint_valid(hint_valid),.i_hint_ready(hint_ready),.i_hint_ready_early(hint_ready_early),
    .o_hint_id(hint_id),.o_hint_config_id(hint_config),.o_hint_p0(hint_p0),.o_hint_q0(hint_q0),
    .i_actual_valid(actual_valid),.i_actual_im2col(actual_im2col),.i_actual_config_id(actual_config),
    .i_actual_p0(actual_p0),.i_actual_q0(actual_q0),.i_actual_rows(actual_rows),
    .i_actual_cols(actual_cols),.i_actual_group(actual_group),.i_actual_slot(actual_slot),
    .o_final_valid(final_valid),.i_final_ready(final_ready),.o_final_id(final_id),
    .o_final_config_id(final_config),.o_final_p0(final_p0),.o_final_q0(final_q0),
    .o_final_rows(final_rows),.o_final_cols(final_cols),.o_final_group(final_group),
    .o_final_slot(final_slot),.o_cancel_all(cancel_all),.o_cancel_valid(cancel_valid),
    .o_cancel_id(cancel_id),.o_cancel_config_id(cancel_config)
  );

  task automatic step;
    @(posedge clk);#1;@(negedge clk);
  endtask
  task automatic check(input logic ok,input string reason);
    checks++;
    if(ok!==1'b1) $fatal(1,"%s",reason);
  endtask

  initial begin
    repeat(2) step();rst_n=1;step();
    config_id=16'h1234;current_p0=37;current_q0=51;next_in_group=1;offer=1;
    step();offer=0;
    check(hint_valid && hint_p0==53 && hint_q0==51 && hint_config==16'h1234 && hint_id==0,"same group hint");
    repeat(3) begin
      step();check(hint_valid && hint_p0==53 && hint_q0==51 && hint_id==0,"hint held during backpressure");
    end
    hint_ready=1;hint_ready_early=1;step();hint_ready=0;hint_ready_early=0;
    check(!hint_valid,"hint accepted once");
    actual_valid=1;actual_config=16'h1234;actual_p0=53;actual_q0=51;
    actual_rows=5;actual_cols=7;actual_group=3;actual_slot=2;step();actual_valid=0;
    check(final_valid && final_id==0 && final_p0==53 && final_q0==51 && final_rows==5 &&
          final_cols==7 && final_group==3 && final_slot==2,"irregular tail description");
    repeat(3) begin
      step();check(final_valid && final_id==0 && final_rows==5 && final_cols==7,"final held during backpressure");
    end
    offer=1;step();offer=0;check(!hint_valid && final_valid,"full final blocks candidate");
    final_ready=1;step();final_ready=0;check(!final_valid,"final accepted");

    next_in_group=0;next_group_valid=1;next_group_p0=77;next_group_q0=103;offer=1;
    step();offer=0;check(hint_valid && hint_id==1 && hint_p0==77 && hint_q0==103,"next group hint");
    context_change=1;hint_ready=1;hint_ready_early=1;step();
    context_change=0;hint_ready=0;hint_ready_early=0;
    check(!cancel_valid && !hint_valid,"next group survives context switch");
    actual_valid=1;actual_p0=77;actual_q0=103;actual_config=16'h1234;actual_rows=11;
    step();actual_valid=0;
    check(final_valid && final_id==1 && final_rows==11,"next group finalized");
    final_ready=1;step();final_ready=0;

    next_in_group=1;next_group_valid=0;current_p0=1;current_q0=9;offer=1;
    step();offer=0;hint_ready=1;hint_ready_early=1;step();hint_ready=0;hint_ready_early=0;
    actual_valid=1;actual_p0=17;actual_q0=9;actual_config=16'h1235;
    step();actual_valid=0;
    check(cancel_valid && cancel_id==2 && cancel_config==16'h1234 && !final_valid,"changed configuration cancels");

    offer=1;step();offer=0;check(hint_valid && hint_id==3,"pending candidate before cancel");
    cancel=1;#1;check(cancel_all,"cancel propagates immediately");step();cancel=0;
    check(cancel_valid && cancel_id==3 && !hint_valid && !final_valid,"cancel clears candidate");
    current_p0=32'hfffffff0;offer=1;step();offer=0;
    check(!hint_valid,"coordinate overflow does not produce hint");

    current_p0=64;current_q0=11;offer=1;step();offer=0;
    hint_ready=1;hint_ready_early=1;actual_valid=1;actual_config=16'h1234;actual_p0=80;actual_q0=11;
    actual_rows=16;actual_cols=16;actual_group=7;actual_slot=4;step();
    actual_valid=0;hint_ready=0;hint_ready_early=0;
    check(final_valid && final_id==4 && final_p0==80 && !hint_valid,"same edge hint and actual accepted");
    final_ready=1;step();final_ready=0;
    current_p0=19;current_q0=27;offer=1;step();offer=0;
    actual_valid=1;actual_p0=35;actual_q0=27;actual_config=16'h1234;
    step();actual_valid=0;
    check(cancel_valid && cancel_id==5 && !final_valid,"unaccepted hint falls back to actual request");
    current_p0=7;current_q0=13;offer=1;step();offer=0;
    context_change=1;#1;check(cancel_all,"same group context change cancels");step();context_change=0;
    check(cancel_valid && cancel_id==6 && !hint_valid,"context switch removes same group hint");
`ifdef FOUR_STATE
    cancel=1'bx;#1;check(cancel_all===1'bx,"unknown cancel propagates");cancel=0;
`endif
    $display("IA_CANDIDATE_HINT_PASS checks=%0d",checks);
    $finish;
  end
endmodule
