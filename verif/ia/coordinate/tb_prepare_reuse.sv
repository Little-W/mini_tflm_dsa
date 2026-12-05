`timescale 1ns/1ps
module tb_prepare_reuse;
  logic clk=0,rst_n=0,cancel=0,offer=0,allow_hint=1,actual_valid=0,commit_valid=0;
  always #5 clk=~clk;
  logic [31:0] current_p0=0,current_q0=0,actual_p0=0,actual_q0=0,actual_rows=0,actual_cols=0,actual_group=0;
  logic [15:0] config_id=1,actual_config=1;
  logic [4:0] actual_slot=0,final_slot;
  logic hint_valid,hint_ready,hint_early,active,bound,final_valid,cancel_all,cancel_valid;
  logic [15:0] hint_id,hint_config,final_id,final_config,cancel_id,cancel_config;
  logic [31:0] hint_p0,hint_q0,final_p0,final_q0,final_rows,final_cols,final_group;
  logic hit,position_hit,reduction_hit;
  logic [31:0] output_y,kernel_y,tap;
  logic [15:0] output_x,kernel_x,channel;
  logic [31:0] commit_id=0,commit_config=0;
  logic [191:0] commit_fields=0;
  wire [191:0] final_fields={final_p0,final_q0,final_rows,final_cols,final_group,32'(final_slot)};
  integer checks=0;

  ia_candidate_hint #(.p_size(16),.p_slot_width(5)) producer (
    .clk,.rst_n,.i_cancel(cancel),.i_context_change(1'b0),.i_offer(offer),
    .i_next_in_group(1'b1),.i_next_group_valid(1'b0),.i_next_group_p0(32'd0),.i_next_group_q0(32'd0),
    .i_im2col(1'b1),.i_config_id(config_id),.i_current_p0(current_p0),.i_current_q0(current_q0),
    .o_hint_valid(hint_valid),.i_hint_ready(hint_ready && allow_hint),.i_hint_ready_early(hint_early && allow_hint),
    .o_hint_id(hint_id),.o_hint_config_id(hint_config),.o_hint_p0(hint_p0),.o_hint_q0(hint_q0),
    .i_actual_valid(actual_valid),.i_actual_im2col(1'b1),.i_actual_config_id(actual_config),
    .i_actual_p0(actual_p0),.i_actual_q0(actual_q0),.i_actual_rows(actual_rows),.i_actual_cols(actual_cols),
    .i_actual_group(actual_group),.i_actual_slot(actual_slot),.o_final_valid(final_valid),.i_final_ready(1'b1),
    .o_final_id(final_id),.o_final_config_id(final_config),.o_final_p0(final_p0),.o_final_q0(final_q0),
    .o_final_rows(final_rows),.o_final_cols(final_cols),.o_final_group(final_group),.o_final_slot(final_slot),
    .o_cancel_all(cancel_all),.o_cancel_valid(cancel_valid),.o_cancel_id(cancel_id),.o_cancel_config_id(cancel_config)
  );
  coordinate_prepare_transaction #(.p_count_width(5),.p_slot_width(5)) consumer (
    .i_clk(clk),.i_rst_n(rst_n),.i_clear(1'b0),.i_cancel(cancel_all || cancel_valid),
    .i_hint_valid(hint_valid && allow_hint),.o_hint_ready(hint_ready),.o_hint_ready_early(hint_early),
    .o_active(active),.o_bound(bound),.o_active_p0(),.o_active_q0(),
    .i_hint_id(32'(hint_id)),.i_hint_config(32'(hint_config)),.i_hint_p0(hint_p0),.i_hint_q0(hint_q0),
    .i_output_width(16'd7),.i_group_channels(16'd17),.i_kernel_width(16'd2),
    .i_final_valid(final_valid),.o_final_ready(),.i_final_id(32'(final_id)),
    .i_final_config(32'(final_config)),.i_final_fields(final_fields),
    .i_commit_valid(commit_valid),.i_commit_id(commit_id),.i_commit_config(commit_config),
    .i_commit_fields(commit_fields),.o_hit(hit),.o_position_hit(position_hit),.o_reduction_hit(reduction_hit),
    .o_output_y(output_y),.o_output_x(output_x),.o_kernel_y(kernel_y),.o_kernel_x(kernel_x),
    .o_tap(tap),.o_channel(channel)
  );
  task automatic step; @(posedge clk);#1;@(negedge clk); endtask
  task automatic check(input logic ok,input string message);
    checks++;if(ok!==1'b1) $fatal(1,"%s",message);
  endtask
  initial begin
    repeat(2) step();rst_n=1;step();
    allow_hint=0;current_p0=37;current_q0=51;offer=1;step();offer=0;
    repeat(3) begin step();check(hint_valid && !active,"candidate stalls before acceptance");end
    allow_hint=1;step();check(active && !hint_valid,"candidate accepted");
    repeat(75) step();
    actual_p0=53;actual_q0=51;actual_rows=5;actual_cols=7;actual_group=3;actual_slot=2;actual_valid=1;
    step();actual_valid=0;step();
    check(bound,"actual description bound");
    commit_id=0;commit_config=1;commit_fields={32'd53,32'd51,32'd5,32'd7,32'd3,32'd2};
    commit_valid=1;#1;
    check(hit && position_hit && reduction_hit && output_y==7 && output_x==4 &&
          tap==3 && channel==0 && kernel_y==1 && kernel_x==1,"reused irregular geometry");
    step();commit_valid=0;check(!active,"matching transaction retired");

    current_p0=1;current_q0=35;offer=1;step();offer=0;step();
    repeat(75) step();
    actual_p0=17;actual_q0=35;actual_rows=9;actual_cols=11;actual_group=4;actual_slot=3;actual_valid=1;
    step();actual_valid=0;step();
    commit_id=1;commit_fields={32'd17,32'd35,32'd8,32'd11,32'd4,32'd3};commit_valid=1;#1;
    check(!hit && !position_hit && !reduction_hit,"different tail does not reuse geometry");
    step();commit_valid=0;check(!active,"mismatched transaction retired");

    current_p0=90;current_q0=17;offer=1;step();offer=0;step();
    check(active,"candidate active before cancellation");
    repeat(5) step();cancel=1;step();cancel=0;step();
    check(!active && !bound && !hit,"cancel removes prepared state");
    $display("IA_PREPARE_REUSE_PASS checks=%0d",checks);$finish;
  end
endmodule
