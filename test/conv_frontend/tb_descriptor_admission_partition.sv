`timescale 1ns/1ps
module tb_descriptor_admission_partition;
  reg [2:0] config_phase;
  reg [1:0] address_phase;
  reg configured, error;
  reg [4:0] pending;
  reg [3:0] current;
  reg check, read_pending;
  reg [2:0] word_source;
  reg write_ready, row_last, chunk_end, prepared_valid, fast, configure, success, failure;
  wire static_ready, early;
  wire [2:0] base, commit_unused, unready_base, unready_commit_unused;
  wire [3:0] actual [2], expected [2];
  wire [2:0] tile_base = base & {3{static_ready}};
  wire [1:0] tile_context = {tile_base[2] && chunk_end,
                            tile_base[0] || (tile_base[1] && chunk_end)};
  wire context_ready = tile_context[0] || (success && tile_context[1]);
  conv_descriptor_static_ready u_static (
    .i_config_phase(config_phase), .i_address_phase(address_phase), .i_configured(configured),
    .i_error(error), .i_pending(pending), .o_ready(static_ready));
  conv_descriptor_phase_context u_phase (
    .i_current(current), .i_check(check), .i_read_pending(read_pending), .i_word_source(word_source),
    .i_write_ready(write_ready), .i_row_last(row_last), .o_base(base), .o_commit(commit_unused),
    .o_early(early), .o_unready_base(unready_base), .o_unready_commit(unready_commit_unused));
  for (genvar p = 0; p < 2; p++) begin : g_test
    conv_descriptor_run_admission #(.p_register_descriptor(p)) u_reference (
      .i_static_ready(static_ready), .i_idle_context(unready_base[0]),
      .i_saved_output(unready_base[1]), .i_response_output(unready_base[2]), .i_early_output(early),
      .i_check(check), .i_write_ready(write_ready), .i_row_last(row_last), .i_chunk_end(chunk_end),
      .i_prepared_valid(prepared_valid), .i_error(error), .i_fast(fast), .i_configure(configure),
      .i_success(success), .i_failure(failure), .o_ready(expected[p][1]), .o_commit(expected[p][0]));
    assign expected[p][3:2] = {static_ready && !configure, context_ready};
    conv_im2col_admission #(.p_register_descriptor(p)) u_actual (
      .i_config_phase(config_phase), .i_address_phase(address_phase), .i_configured(configured),
      .i_error(error), .i_pending(pending), .i_current(current), .i_check(check),
      .i_read_pending(read_pending), .i_word_source(word_source), .i_write_ready(write_ready),
      .i_row_last(row_last), .i_chunk_end(chunk_end), .i_prepared_valid(prepared_valid),
      .i_fast(fast), .i_configure(configure), .i_success(success), .i_failure(failure),
      .o_admission_ready(actual[p][3]), .o_ready_context(actual[p][2]),
      .o_ready(actual[p][1]), .o_commit(actual[p][0]));
  end
  reg [28:0] stimulus;
  initial begin
    for (int n = 0; n < 20000; n++) begin
      stimulus = $random;
      if (n % 3 == 0) stimulus[$urandom_range(28, 0)] = 1'bx;
      if (n % 7 == 0) stimulus[$urandom_range(28, 0)] = 1'bz;
      {config_phase, address_phase, configured, error, pending, current, check, read_pending,
       word_source, write_ready, row_last, chunk_end, prepared_valid, fast, configure, success, failure} = stimulus;
      #1;
      for (int p = 0; p < 2; p++)
        if (actual[p] !== expected[p]) $fatal(1, "parameter %0d mismatch at %0d", p, n);
    end
    $display("descriptor admission four-state comparison passed");
    $finish;
  end
endmodule
