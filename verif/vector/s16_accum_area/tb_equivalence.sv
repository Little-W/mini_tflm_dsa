`timescale 1ns/1ps
module tb_equivalence;
  logic clk = 0;
  always #5 clk = ~clk;
  logic rst_n, i_flush, i_initialize, i_issue_valid, i_snapshot_request, i_snapshot_ready;
  logic [1023:0] i_bias;
  logic [4:0] i_issue_base;
  logic [7:0] i_issue_mask;
  logic [127:0] i_activation;
  logic [63:0] i_weight;
  wire ready_ref, valid_ref, pending_ref, overflow_ref;
  wire ready_new, valid_new, pending_new, overflow_new;
  wire [1023:0] data_ref, data_new;
  int unsigned base_choice;

  s16_dw_vector_accum_grouped ref_dut (
    .clk, .rst_n, .i_flush, .i_initialize, .i_bias, .i_issue_valid,
    .o_issue_ready(ready_ref), .i_issue_base, .i_issue_mask, .i_activation, .i_weight,
    .i_snapshot_request, .o_snapshot_valid(valid_ref), .i_snapshot_ready,
    .o_snapshot_data(data_ref), .o_pending(pending_ref), .o_snapshot_overflow(overflow_ref)
  );
`ifdef ACCUM_OPERAND
  s16_dw_vector_accum_operand new_dut (
`elsif ACCUM_FAST_OVERFLOW
  s16_dw_vector_accum_fast_overflow new_dut (
`elsif ACCUM_DUAL
  s16_dw_vector_accum_dual new_dut (
`elsif ACCUM_PARALLEL_OVERFLOW
  s16_dw_vector_accum_parallel_overflow new_dut (
`else
  s16_dw_vector_accum_candidate new_dut (
`endif
    .clk, .rst_n, .i_flush, .i_initialize, .i_bias, .i_issue_valid,
    .o_issue_ready(ready_new), .i_issue_base, .i_issue_mask, .i_activation, .i_weight,
    .i_snapshot_request, .o_snapshot_valid(valid_new), .i_snapshot_ready,
    .o_snapshot_data(data_new), .o_pending(pending_new), .o_snapshot_overflow(overflow_new)
  );
  task automatic check(input int cycle);
    #1;
    if ({ready_ref, valid_ref, pending_ref, overflow_ref, data_ref} !==
        {ready_new, valid_new, pending_new, overflow_new, data_new})
      $fatal(1, "mismatch at cycle %0d", cycle);
  endtask
  initial begin
    rst_n=0; i_flush=0; i_initialize=0; i_bias='0; i_issue_valid=0;
    i_issue_base=0; i_issue_mask=0; i_activation=0; i_weight=0;
    i_snapshot_request=0; i_snapshot_ready=0;
    repeat (12) @(negedge clk);
    rst_n=1; i_initialize=1;
    for (int lane=0; lane<16; lane++) begin
      case (lane % 4)
        0: i_bias[64*lane+:64] = 64'h7fff_ffff_ffff_ffff;
        1: i_bias[64*lane+:64] = 64'h8000_0000_0000_0000;
        2: i_bias[64*lane+:64] = 64'h0000_7fff_ffff_ffff;
        3: i_bias[64*lane+:64] = 64'hffff_7fff_ffff_ffff;
      endcase
    end
    @(negedge clk); i_initialize=0;
    i_issue_valid=1; i_issue_mask=8'h05; i_issue_base=0;
    i_activation[15:0]=16'd1; i_weight[7:0]=8'd1;
    i_activation[47:32]=16'd1; i_weight[23:16]=8'd1;
    @(negedge clk);
    check(-4);
    if (data_ref[63:0] !== 64'h8000_0000_0000_0000 ||
        data_ref[191:128] !== 64'h0000_8000_0000_0000 || !overflow_ref)
      $fatal(1, "positive boundary crossing failed");
    i_activation[15:0]=16'hffff; i_activation[47:32]=16'hffff;
    @(negedge clk); i_issue_valid=0;
    check(-3);
    if (data_ref[63:0] !== 64'h7fff_ffff_ffff_ffff ||
        data_ref[191:128] !== 64'h0000_7fff_ffff_ffff || !overflow_ref)
      $fatal(1, "boundary return failed");
    @(negedge clk);
    i_initialize=1; i_bias='0; i_bias[127:64]=64'h8000_0000_0000_0000;
    @(negedge clk); i_initialize=0; i_issue_valid=1; i_issue_base=0; i_issue_mask=8'h02;
    i_activation='0; i_weight='0; i_activation[31:16]=16'hffff; i_weight[15:8]=8'd1;
    @(negedge clk); check(-10);
    if (data_ref[127:64] !== 64'h7fff_ffff_ffff_ffff || !overflow_ref)
      $fatal(1, "negative boundary crossing failed");
    i_issue_base=8; i_issue_mask=8'h01; i_activation[15:0]=16'd2; i_weight[7:0]=8'd1;
    @(negedge clk); check(-11);
    if (data_ref[64*8+:64] !== 64'd2 || data_ref[127:64] !== 64'h7fff_ffff_ffff_ffff)
      $fatal(1, "cross-group update failed");
    i_snapshot_request=1; i_snapshot_ready=0; i_issue_valid=1;
    check(-12);
    if (!valid_ref || ready_ref) $fatal(1, "snapshot stall failed");
    @(negedge clk); check(-13);
    i_snapshot_ready=1; check(-14);
    @(negedge clk); check(-15);
    if (pending_ref || overflow_ref || data_ref[64*8+:64] !== 64'd0)
      $fatal(1, "snapshot acceptance failed");
    i_snapshot_request=0; i_snapshot_ready=0; i_issue_base=0; i_issue_mask=1;
    @(negedge clk); i_flush=1; check(-16);
    @(negedge clk); check(-17);
    if (pending_ref || overflow_ref) $fatal(1, "flush failed");
    i_flush=0;
    for (int cycle=0; cycle<30000; cycle++) begin
      i_flush = ($urandom_range(0,99)==0);
      i_initialize = ($urandom_range(0,99)==0);
      i_issue_valid = ($urandom_range(0,4)!=0);
      base_choice = $urandom_range(0,9);
      case (base_choice)
        0: i_issue_base = 5'd3;
        1: i_issue_base = 5'd16;
        2,3,4,5: i_issue_base = 5'd8;
        default: i_issue_base = 5'd0;
      endcase
      i_issue_mask = 8'($urandom);
      i_snapshot_request = ($urandom_range(0,7)==0);
      i_snapshot_ready = ($urandom_range(0,2)!=0);
      for (int j=0; j<4; j++) i_activation[32*j+:32] = $urandom;
      for (int j=0; j<2; j++) i_weight[32*j+:32] = $urandom;
      if (cycle % 701 == 0) begin
        for (int j=0; j<32; j++) i_bias[32*j+:32] = $urandom;
      end
      check(cycle);
      @(posedge clk); check(cycle);
      @(negedge clk);
    end
    $display("PASS: 30000 cycles");
    $finish;
  end
endmodule
