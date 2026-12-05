`timescale 1ns/1ps
module tb_netlist_random_xz;
  logic clk=0;
  always #5 clk=~clk;
  logic rst_n, i_flush, i_initialize, i_issue_valid, i_snapshot_request, i_snapshot_ready;
  logic [1023:0] i_bias;
  logic [4:0] i_issue_base;
  logic [7:0] i_issue_mask;
  logic [127:0] i_activation;
  logic [63:0] i_weight;
  wire ready_ref, valid_ref, pending_ref, overflow_ref;
  wire ready_new, valid_new, pending_new, overflow_new;
  wire [1023:0] data_ref, data_new;
  int unsigned choice;
  int differences=0;
  s16_dw_vector_accum_grouped ref_dut (
    .clk, .rst_n, .i_flush, .i_initialize, .i_bias, .i_issue_valid,
    .o_issue_ready(ready_ref), .i_issue_base, .i_issue_mask, .i_activation, .i_weight,
    .i_snapshot_request, .o_snapshot_valid(valid_ref), .i_snapshot_ready,
    .o_snapshot_data(data_ref), .o_pending(pending_ref), .o_snapshot_overflow(overflow_ref)
  );
  s16_dw_vector_accum_candidate new_dut (
    .clk, .rst_n, .i_flush, .i_initialize, .i_bias, .i_issue_valid,
    .o_issue_ready(ready_new), .i_issue_base, .i_issue_mask, .i_activation, .i_weight,
    .i_snapshot_request, .o_snapshot_valid(valid_new), .i_snapshot_ready,
    .o_snapshot_data(data_new), .o_pending(pending_new), .o_snapshot_overflow(overflow_new)
  );
  task automatic compare(input int cycle, input string phase);
    int bits_different;
    #1; bits_different=0;
    for (int j=0; j<1024; j++) if (data_ref[j] !== data_new[j]) bits_different++;
    if (bits_different || {ready_ref,valid_ref,pending_ref,overflow_ref} !==
                          {ready_new,valid_new,pending_new,overflow_new}) begin
      $display("DIFFER cycle=%0d %s bits=%0d controls=%b%b%b%b/%b%b%b%b",
        cycle,phase,bits_different,ready_ref,valid_ref,pending_ref,overflow_ref,
        ready_new,valid_new,pending_new,overflow_new);
      differences++;
    end
  endtask
  initial begin
    rst_n=0; i_flush=0; i_initialize=0; i_issue_valid=0; i_snapshot_request=0;
    i_snapshot_ready=0; i_issue_base=0; i_issue_mask=0; i_bias=0; i_activation=0; i_weight=0;
    repeat (15) @(negedge clk);
    rst_n=1; i_initialize=1; @(negedge clk); i_initialize=0;
    for (int cycle=0; cycle<2000; cycle++) begin
      i_initialize=($urandom_range(0,24)==0);
      i_flush=($urandom_range(0,30)==0);
      i_issue_valid=($urandom_range(0,3)!=0);
      choice=$urandom_range(0,11);
      case (choice)
        0: i_issue_base=5'b0x000;
        1: i_issue_base=5'b0z000;
        2: i_issue_base=5'd3;
        3,4,5,6: i_issue_base=5'd8;
        default: i_issue_base=5'd0;
      endcase
      i_issue_mask=8'($urandom);
      if (cycle%41==0) i_issue_mask[0]=1'bx;
      if (cycle%59==0) i_issue_mask[0]=1'bz;
      i_snapshot_request=($urandom_range(0,5)==0);
      i_snapshot_ready=($urandom_range(0,1)==1);
      for (int j=0; j<4; j++) i_activation[32*j+:32]=$urandom;
      for (int j=0; j<2; j++) i_weight[32*j+:32]=$urandom;
      for (int j=0; j<32; j++) i_bias[32*j+:32]=$urandom;
      if (cycle%43==0) i_activation[0]=1'bx;
      if (cycle%47==0) i_weight[0]=1'bz;
      if (cycle%61==0) i_flush=1'bx;
      compare(cycle,"before");
      @(posedge clk); compare(cycle,"after");
      @(negedge clk);
    end
    $display("Random X/Z differing observations: %0d",differences);
    $finish;
  end
endmodule
