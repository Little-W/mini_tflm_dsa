`timescale 1ns/1ps
module tb_netlist_z;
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
  task automatic compare(input string label);
    int data_bits;
    #1; data_bits=0;
    for (int j=0; j<1024; j++) begin
      if (data_ref[j] !== data_new[j]) begin
        data_bits++;
        $display("BIT %s %0d %b/%b",label,j,data_ref[j],data_new[j]);
      end
    end
    if (data_bits || {ready_ref,valid_ref,pending_ref,overflow_ref} !==
                     {ready_new,valid_new,pending_new,overflow_new}) begin
      $display("DIFFER %s bits=%0d controls=%b%b%b%b/%b%b%b%b",label,data_bits,
        ready_ref,valid_ref,pending_ref,overflow_ref,ready_new,valid_new,pending_new,overflow_new);
      differences++;
    end
  endtask
  initial begin
    rst_n=0; i_flush=0; i_initialize=0; i_issue_valid=0; i_snapshot_request=0;
    i_snapshot_ready=0; i_issue_base=0; i_issue_mask=1; i_bias=0; i_activation=0; i_weight=0;
    repeat (15) @(negedge clk);
    for (int bit_index=0; bit_index<64; bit_index++) begin
      rst_n=0; i_initialize=0; i_issue_valid=0; i_snapshot_request=0;
      i_bias='0; i_bias[63:0]=64'h7fff_8000_0000_0000; i_bias[bit_index]=1'bz;
      @(negedge clk); rst_n=1; i_initialize=1;
      @(negedge clk); i_initialize=0; i_issue_valid=1;
      i_activation[15:0]=1; i_weight[7:0]=1;
      @(negedge clk); i_issue_valid=0; i_snapshot_request=1; i_snapshot_ready=0;
      compare($sformatf("bias Z bit %0d pending",bit_index));
      @(negedge clk); compare($sformatf("bias Z bit %0d committed",bit_index));
    end
    rst_n=0; i_initialize=0; i_issue_valid=0; i_snapshot_request=0; i_bias='0;
    @(negedge clk); rst_n=1; i_initialize=1;
    @(negedge clk); i_initialize=0; i_issue_valid=1;
    @(negedge clk); i_issue_valid=0;
    @(negedge clk); i_issue_valid=1; i_issue_base=5'b0x000;
    @(negedge clk); i_issue_valid=0; i_snapshot_request=1; i_snapshot_ready=0;
    compare("unknown base after committed product");
    i_snapshot_ready=1; compare("unknown base snapshot accepted");
    $display("Z differing observations: %0d",differences);
    $finish;
  end
endmodule
