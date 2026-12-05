`timescale 1ns/1ps
module tb_four_state;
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
  int failures=0;
  logic [23:0] injected_product;
  int unsigned choice;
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
  task automatic check(input string name);
    int different;
    #1;
    different=0;
    for (int bit_index=0; bit_index<1024; bit_index++)
      if (data_ref[bit_index] !== data_new[bit_index]) different++;
    if ({ready_ref,valid_ref,pending_ref,overflow_ref} !==
        {ready_new,valid_new,pending_new,overflow_new} || different != 0) begin
      $display("DIFFER %s: data bits=%0d control ref=%b%b%b%b candidate=%b%b%b%b lane0 ref=%h candidate=%h",
               name,different,ready_ref,valid_ref,pending_ref,overflow_ref,
               ready_new,valid_new,pending_new,overflow_new,data_ref[63:0],data_new[63:0]);
      failures++;
    end else $display("MATCH %s",name);
  endtask
  task automatic initialize(input logic [63:0] bias);
    @(negedge clk); rst_n=0; i_flush=0; i_initialize=0; i_issue_valid=0;
    i_snapshot_request=0; i_snapshot_ready=0; i_issue_base=0; i_issue_mask=1;
    i_bias='0; i_bias[63:0]=bias; i_activation='0; i_weight='0;
    @(negedge clk); rst_n=1; i_initialize=1;
    @(negedge clk); i_initialize=0;
  endtask
  task automatic issue(input logic [15:0] a, input logic [7:0] w);
    i_issue_valid=1; i_activation[15:0]=a; i_weight[7:0]=w;
    @(negedge clk);
  endtask
  initial begin
    for (int unknown_bit=0; unknown_bit<64; unknown_bit++) begin
      for (int kind=0; kind<2; kind++) begin
        initialize(64'h7fff_8000_0000_0000);
        i_bias[unknown_bit] = kind == 0 ? 1'bx : 1'bz;
        i_initialize=1;
        @(negedge clk); i_initialize=0;
        issue(16'd1,8'd1); i_issue_valid=0;
        check($sformatf("bias bit %0d kind %0d pending",unknown_bit,kind));
        @(negedge clk);
        check($sformatf("bias bit %0d kind %0d committed",unknown_bit,kind));
      end
    end
    for (int unknown_bit=0; unknown_bit<24; unknown_bit++) begin
      for (int kind=0; kind<2; kind++) begin
        initialize(64'h7fff_ffff_ffff_ffff);
        issue(16'd1,8'd1); i_issue_valid=0;
        injected_product = 24'h000001;
        injected_product[unknown_bit] = kind == 0 ? 1'bx : 1'bz;
        force ref_dut.product[0] = injected_product;
        force new_dut.product[0] = injected_product;
        check($sformatf("product bit %0d kind %0d",unknown_bit,kind));
        release ref_dut.product[0];
        release new_dut.product[0];
      end
    end
    initialize(64'h0000000100000000);
    i_bias[40]=1'bx; i_initialize=1;
    @(negedge clk); i_initialize=0;
    issue(16'd1,8'd1); i_issue_valid=0; check("bias upper X pending");
    @(negedge clk); check("bias upper X committed");

    initialize(64'h0000000100000000);
    i_bias[40]=1'bz; i_initialize=1;
    @(negedge clk); i_initialize=0;
    issue(16'd1,8'd1); i_issue_valid=0; check("bias upper Z pending");
    @(negedge clk); check("bias upper Z committed");

    initialize(64'h7fff_ffff_ffff_ffff);
    issue(16'h00x1,8'd1); i_issue_valid=0; check("activation X and overflow");
    @(negedge clk); check("activation X committed");

    initialize(64'h7fff_ffff_ffff_ffff);
    issue(16'd1,8'h0z); i_issue_valid=0; check("weight Z and overflow");

    initialize(64'h7fff_ffff_ffff_ffff);
    issue(16'd1,8'd1); i_issue_valid=0;
    injected_product = 24'h0000x1;
    force ref_dut.product[0] = injected_product;
    force new_dut.product[0] = injected_product;
    check("partially unknown product X");
    release ref_dut.product[0]; release new_dut.product[0];

    initialize(64'h8000_0000_0000_0000);
    issue(16'd1,8'd1); i_issue_valid=0;
    injected_product = 24'hz00001;
    force ref_dut.product[0] = injected_product;
    force new_dut.product[0] = injected_product;
    check("partially unknown product Z sign and overflow");
    release ref_dut.product[0]; release new_dut.product[0];

    initialize(64'd1);
    issue(16'd1,8'd1); i_issue_valid=0;
    @(negedge clk);
    i_bias[63:0]=64'd8; i_initialize=1;
    @(negedge clk); i_initialize=0;
    i_issue_valid=1; i_issue_base=5'b0x000; i_issue_mask=1;
    @(negedge clk); i_issue_valid=0; check("unknown base after bias reload");
    i_snapshot_request=1; i_snapshot_ready=0; check("unknown base snapshot");

    initialize(64'd0);
    issue(16'd1,8'd1); i_issue_valid=0;
    @(negedge clk);
    i_issue_valid=1; i_issue_base=5'b0x000;
    @(negedge clk); i_issue_valid=0; check("unknown base after committed product");
    i_snapshot_request=1; i_snapshot_ready=0; check("unknown base after commit snapshot");

    initialize(64'd5);
    i_issue_valid=1; i_issue_mask=8'b0000000x;
    i_activation[15:0]=16'd1; i_weight[7:0]=1;
    @(negedge clk); check("unknown mask pending");
    i_issue_mask=1; @(negedge clk); i_issue_valid=0;
    check("unknown mask then same group");

    initialize(64'h0000000100000000);
    issue(16'd1,8'd1); check("same group first");
    i_activation[15:0]=16'h00x1;
    @(negedge clk); check("same group partial unknown product");
    i_issue_valid=0; i_snapshot_request=1; i_snapshot_ready=0;
    check("same group snapshot held");
    i_flush=1'bx; check("unknown flush pending");
    @(negedge clk); check("unknown flush edge");
    i_flush=1'b1; @(negedge clk); check("flush clears pending");
    initialize(64'd0);
    for (int cycle=0; cycle<2000; cycle++) begin
      i_initialize = ($urandom_range(0,24)==0);
      i_flush = ($urandom_range(0,30)==0);
      i_issue_valid = ($urandom_range(0,3)!=0);
      choice = $urandom_range(0,11);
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
      check($sformatf("random X/Z pre-edge %0d",cycle));
      @(posedge clk); check($sformatf("random X/Z post-edge %0d",cycle));
      @(negedge clk);
    end
    if (failures != 0) $fatal(1,"four-state differences: %0d",failures);
    $display("PASS: four-state comparisons");
    $finish;
  end
endmodule
