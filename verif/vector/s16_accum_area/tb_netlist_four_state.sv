`timescale 1ns/1ps
module tb_netlist_four_state;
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
`ifdef ACCUM_FAST_OVERFLOW
  s16_dw_vector_accum_fast_overflow new_dut (
`else
  s16_dw_vector_accum_candidate new_dut (
`endif
    .clk, .rst_n, .i_flush, .i_initialize, .i_bias, .i_issue_valid,
    .o_issue_ready(ready_new), .i_issue_base, .i_issue_mask, .i_activation, .i_weight,
    .i_snapshot_request, .o_snapshot_valid(valid_new), .i_snapshot_ready,
    .o_snapshot_data(data_new), .o_pending(pending_new), .o_snapshot_overflow(overflow_new)
  );
  task automatic check(input string label);
    int bits_different;
    #1;
    bits_different=0;
    for (int j=0; j<1024; j++)
      if (data_ref[j] !== data_new[j]) bits_different++;
    if (bits_different != 0 ||
        {ready_ref,valid_ref,pending_ref,overflow_ref} !== {ready_new,valid_new,pending_new,overflow_new}) begin
      $display("DIFFER %s: data bits %0d, control RTL=%b%b%b%b netlist=%b%b%b%b",
               label,bits_different,ready_ref,valid_ref,pending_ref,overflow_ref,
               ready_new,valid_new,pending_new,overflow_new);
      differences++;
    end else $display("MATCH %s",label);
  endtask
  task automatic initialize(input logic [63:0] bias);
    @(negedge clk); rst_n=0; i_flush=0; i_initialize=0; i_issue_valid=0;
    i_snapshot_request=0; i_snapshot_ready=0; i_issue_base=0; i_issue_mask=1;
    i_bias='0; i_bias[63:0]=bias; i_activation='0; i_weight='0;
    @(negedge clk); rst_n=1; i_initialize=1;
    @(negedge clk); i_initialize=0;
  endtask
  task automatic observe(input string label);
    #1;
    $display("OBS %s ready=%b/%b valid=%b/%b pending=%b/%b overflow=%b/%b lane0=%h/%h lane1=%h/%h",
             label,ready_ref,ready_new,valid_ref,valid_new,pending_ref,pending_new,
             overflow_ref,overflow_new,data_ref[63:0],data_new[63:0],data_ref[127:64],data_new[127:64]);
    for (int j=0; j<64; j++) begin
      if (data_ref[j] !== data_new[j])
        $display("BIT %s %0d %b/%b",label,j,data_ref[j],data_new[j]);
    end
  endtask
  initial begin
    rst_n=0; i_flush=0; i_initialize=0; i_issue_valid=0; i_snapshot_request=0;
    i_snapshot_ready=0; i_issue_base=0; i_issue_mask=0; i_bias=0; i_activation=0; i_weight=0;
    repeat (15) @(negedge clk);
    for (int bit_index=0; bit_index<64; bit_index++) begin
      initialize(64'h7fff_8000_0000_0000);
      i_bias[bit_index]=1'bx; i_initialize=1;
      @(negedge clk); i_initialize=0;
      i_issue_valid=1; i_activation[15:0]=1; i_weight[7:0]=1;
      @(negedge clk); i_issue_valid=0;
      check($sformatf("bias X bit %0d pending",bit_index));
    end
    initialize(64'h7fff_ffff_ffff_ffff);
    i_issue_valid=1; i_activation[15:0]=16'h00x1; i_weight[7:0]=1;
    @(negedge clk); i_issue_valid=0; check("activation X");
    i_flush=1'bx; check("flush X");
    initialize(64'h7fff_8000_0000_0000);
    i_bias[24]=1'bx; i_initialize=1;
    @(negedge clk); i_initialize=0; observe("loaded bias");
    i_issue_valid=1; i_issue_mask=0; i_activation[15:0]=1; i_weight[7:0]=1;
    @(negedge clk); i_issue_valid=0; observe("masked lane pending");
    @(negedge clk); observe("masked lane committed");
    i_issue_valid=1; i_issue_mask=1;
    @(negedge clk); i_issue_valid=0; observe("enabled lane pending");
    i_snapshot_request=1; i_snapshot_ready=0; observe("snapshot pending stalled");
    @(negedge clk); observe("snapshot committed stalled");
    i_snapshot_ready=1; observe("snapshot accepted");
    @(negedge clk); observe("reloaded after snapshot");
    i_snapshot_request=0; i_snapshot_ready=0; i_flush=1;
    @(negedge clk); observe("flush");
    initialize(64'h7fff_8000_0000_0000);
    i_bias[24]=1'bx; i_initialize=1;
    @(negedge clk); i_initialize=0;
    i_issue_valid=1; i_issue_mask=1; i_activation[15:0]=1; i_weight[7:0]=1;
    @(negedge clk); i_issue_valid=0; i_snapshot_request=1; i_snapshot_ready=1;
    observe("snapshot pending accepted");
    @(negedge clk); observe("snapshot accepted next cycle");
    $display("Four-state differing observations: %0d",differences);
    $finish;
  end
endmodule
