`timescale 1ns/1ps

// Cycle-by-cycle reference check for the pipelined grouped accumulator.
module tb_pipeline_accum_equivalence;
  logic clk = 1'b0;
  always #5 clk = ~clk;

  logic rst_n = 1'b0;
  logic i_flush = 1'b0;
  logic i_initialize = 1'b0;
  logic [1023:0] i_bias = '0;
  logic i_issue_valid = 1'b0;
  logic [4:0] i_issue_base = '0;
  logic [7:0] i_issue_mask = '0;
  logic [127:0] i_activation = '0;
  logic [63:0] i_weight = '0;
  logic i_snapshot_request = 1'b0;
  logic i_snapshot_ready = 1'b0;

  logic ref_issue_ready, ref_snapshot_valid, ref_pending, ref_overflow;
  logic [1023:0] ref_snapshot_data;
  logic candidate_issue_ready, candidate_snapshot_valid, candidate_pending, candidate_overflow;
  logic [1023:0] candidate_snapshot_data;
  integer seed = 32'h6a51d037;
  integer trial;

  s16_dw_vector_accum_grouped_reference u_reference (
    .clk(clk), .rst_n(rst_n), .i_flush(i_flush), .i_initialize(i_initialize),
    .i_bias(i_bias), .i_issue_valid(i_issue_valid), .o_issue_ready(ref_issue_ready),
    .i_issue_base(i_issue_base), .i_issue_mask(i_issue_mask),
    .i_activation(i_activation), .i_weight(i_weight),
    .i_snapshot_request(i_snapshot_request), .o_snapshot_valid(ref_snapshot_valid),
    .i_snapshot_ready(i_snapshot_ready), .o_snapshot_data(ref_snapshot_data),
    .o_pending(ref_pending), .o_snapshot_overflow(ref_overflow)
  );

  s16_dw_vector_accum_grouped_candidate u_candidate (
    .clk(clk), .rst_n(rst_n), .i_flush(i_flush), .i_initialize(i_initialize),
    .i_bias(i_bias), .i_issue_valid(i_issue_valid), .o_issue_ready(candidate_issue_ready),
    .i_issue_base(i_issue_base), .i_issue_mask(i_issue_mask),
    .i_activation(i_activation), .i_weight(i_weight),
    .i_snapshot_request(i_snapshot_request), .o_snapshot_valid(candidate_snapshot_valid),
    .i_snapshot_ready(i_snapshot_ready), .o_snapshot_data(candidate_snapshot_data),
    .o_pending(candidate_pending), .o_snapshot_overflow(candidate_overflow)
  );

  task automatic compare_outputs(input integer check_id);
    #1;
    if ({ref_issue_ready, ref_snapshot_valid, ref_snapshot_data, ref_pending, ref_overflow} !==
        {candidate_issue_ready, candidate_snapshot_valid, candidate_snapshot_data,
         candidate_pending, candidate_overflow}) begin
      $display("mismatch t=%0t check=%0d ready=%b/%b valid=%b/%b pending=%b/%b overflow=%b/%b",
               $time, check_id, ref_issue_ready, candidate_issue_ready,
               ref_snapshot_valid, candidate_snapshot_valid, ref_pending,
               candidate_pending, ref_overflow, candidate_overflow);
      $display("reference lane0=%h candidate lane0=%h",
               ref_snapshot_data[63:0], candidate_snapshot_data[63:0]);
      $fatal(1, "pipeline mismatch at check=%0d", check_id);
    end
  endtask

  task automatic initialize_unit;
    @(negedge clk);
    rst_n = 1'b0;
    i_flush = 1'b0;
    i_initialize = 1'b0;
    i_issue_valid = 1'b0;
    i_snapshot_request = 1'b0;
    i_snapshot_ready = 1'b0;
    i_issue_base = '0;
    i_issue_mask = '0;
    i_activation = '0;
    i_weight = '0;
    i_bias = '0;
    repeat (2) @(negedge clk);
    rst_n = 1'b1;
    i_initialize = 1'b1;
    @(posedge clk);
    compare_outputs(-1);
    @(negedge clk);
    i_initialize = 1'b0;
  endtask

  initial begin
    initialize_unit();

    // Consecutive same-group issues exercise accumulator forwarding into the
    // registered overflow calculation.
    @(negedge clk);
    i_issue_valid = 1'b1;
    i_issue_base = 5'd0;
    i_issue_mask = 8'hff;
    i_activation[15:0] = 16'sd1;
    i_weight[7:0] = 8'sd1;
    @(posedge clk);
    compare_outputs(0);
    @(negedge clk);
    i_issue_base = 5'd0;
    i_activation[15:0] = 16'sd2;
    @(posedge clk);
    compare_outputs(1);
    @(negedge clk);
    i_issue_valid = 1'b0;
    i_snapshot_request = 1'b1;
    i_snapshot_ready = 1'b1;
    @(posedge clk);
    compare_outputs(2);
    initialize_unit();

    // Repeated same-group issues exercise forwarding and overflow at the exact
    // positive signed boundary without forcing internal accumulator state.
    @(negedge clk);
    i_issue_valid = 1'b1;
    i_issue_base = 5'd0;
    i_issue_mask = 8'h01;
    i_activation[15:0] = 16'sd32767;
    i_weight[7:0] = 8'sd127;
    for (trial = 0; trial < 517; trial++) begin
      @(posedge clk);
      compare_outputs(3 + trial);
      if (trial == 515 && candidate_overflow !== 1'b0)
        $fatal(1, "positive overflow occurred before the signed boundary");
      if (trial == 516 && candidate_overflow !== 1'b1)
        $fatal(1, "same-group forwarding did not capture positive overflow");
      @(negedge clk);
    end
    i_issue_valid = 1'b0;
    @(posedge clk);
    compare_outputs(520);
    initialize_unit();

    // Verify positive and negative overflow on the cycle the captured product
    // becomes pending.
    @(negedge clk);
    force u_reference.accum[0] = 32'h7fff_ffff;
    force u_candidate.accum[0] = 32'h7fff_ffff;
    i_issue_valid = 1'b1;
    i_issue_base = 5'd0;
    i_issue_mask = 8'h01;
    i_activation[15:0] = 16'sd1;
    i_weight[7:0] = 8'sd1;
    @(posedge clk);
    compare_outputs(521);
    if (candidate_overflow !== 1'b1) $fatal(1, "positive overflow was not captured");
    release u_reference.accum[0];
    release u_candidate.accum[0];
    initialize_unit();

    @(negedge clk);
    force u_reference.accum[0] = 32'h8000_0000;
    force u_candidate.accum[0] = 32'h8000_0000;
    i_issue_valid = 1'b1;
    i_issue_base = 5'd0;
    i_issue_mask = 8'h01;
    i_activation[15:0] = 16'sd1;
    i_weight[7:0] = -8'sd1;
    @(posedge clk);
    compare_outputs(522);
    if (candidate_overflow !== 1'b1) $fatal(1, "negative overflow was not captured");
    release u_reference.accum[0];
    release u_candidate.accum[0];
    initialize_unit();

    // Randomized cycle-by-cycle comparison includes X/Z in data and selected
    // handshake controls to check four-state propagation and event priority.
    for (trial = 0; trial < 512; trial++) begin
      @(negedge clk);
      i_flush = (trial % 73) == 0;
      i_initialize = (trial % 101) == 0;
      i_issue_valid = (trial % 3) != 0;
      i_issue_base = (trial % 4) < 2 ? ((trial % 4) == 0 ? 5'd0 : 5'd8) :
                     ((trial % 4) == 2 ? 5'd1 : 5'd9);
      i_issue_mask = 8'($urandom(seed));
      i_snapshot_request = (trial % 11) == 0;
      i_snapshot_ready = (trial % 2) != 0;
      i_bias = {$urandom(seed), $urandom(seed), $urandom(seed), $urandom(seed),
                $urandom(seed), $urandom(seed), $urandom(seed), $urandom(seed),
                $urandom(seed), $urandom(seed), $urandom(seed), $urandom(seed),
                $urandom(seed), $urandom(seed), $urandom(seed), $urandom(seed),
                $urandom(seed), $urandom(seed), $urandom(seed), $urandom(seed),
                $urandom(seed), $urandom(seed), $urandom(seed), $urandom(seed),
                $urandom(seed), $urandom(seed), $urandom(seed), $urandom(seed),
                $urandom(seed), $urandom(seed), $urandom(seed), $urandom(seed)};
      i_activation = {$urandom(seed), $urandom(seed), $urandom(seed), $urandom(seed)};
      i_weight = {$urandom(seed), $urandom(seed)};
      if ((trial % 8) == 0) i_activation[(trial * 13) % 128] = 1'bx;
      if ((trial % 8) == 1) i_weight[(trial * 7) % 64] = 1'bz;
      if ((trial % 9) == 2) i_bias[(trial * 11) % 1024] = 1'bx;
      if (trial == 17) i_issue_valid = 1'bx;
      if (trial == 29) i_snapshot_ready = 1'bx;
      if (trial == 33) i_issue_mask[0] = 1'bx;
      if (trial == 34) i_issue_mask[1] = 1'bz;
      if (trial == 35) i_issue_base = 5'b0x000;
      if (trial == 36) i_flush = 1'bx;
      if (trial == 37) i_initialize = 1'bx;
      if (trial == 38) i_snapshot_request = 1'bx;
      compare_outputs(trial * 2);
      @(posedge clk);
      compare_outputs(trial * 2 + 1);
    end

    $display("S16_PIPELINE_EQUIVALENCE_PASS checks=%0d", 2 * trial + 523);
    $finish;
  end
endmodule
