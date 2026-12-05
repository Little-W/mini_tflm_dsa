`timescale 1ns/1ps
module frontend_tb;
  import conv_im2col_pkg::*;
  logic i_clk=0, i_rst_n=0;
  always #5 i_clk=~i_clk;
  logic i_configure=0, i_error=0, i_response_failure=0, i_tile_commit=0;
  conv_cfg_t i_configuration='0;
  logic i_request_valid=0, i_cache_ready=0, i_cancel=0;
  logic [31:0] i_address=0, i_pixel=0, i_index_reference=0;
  logic i_short_pixel=0, i_index_valid=1, i_geometry=0, i_event_first=0;
  logic [4:0] i_index_shift=0;
  logic [31:0] i_epoch=0, i_progress=0;
  logic [15:0] i_y=0;
  logic i_stream=0, i_wait=0, i_future=0, i_advance=0;
  logic i_row_eligible=0, i_row_wrap=0, i_narrow=0, i_past_active=0;
  logic [4:0] i_row=0, i_rows=0, i_column=0, i_columns=0, i_active_columns=0, i_next_row=0;
  logic [15:0] i_channel=0, i_initial_channel=0, i_next_input_x=0, i_output_x=0;
  logic [31:0] i_seed_address=0, i_seed_pixel=0;
  wire o_request_valid, o_request_ready, o_capture_ready, o_cache_valid, o_pending, o_preview_valid;
  wire [31:0] o_address, o_index, o_epoch, o_progress;
  wire o_index_valid, o_geometry, o_event_first;
  wire [15:0] o_y;

  conv_im2col_request_pipeline #(.p_word_shift(2), .p_response_depth(2),
    .p_registered(1), .p_lookahead(0), .p_future_request(1)) dut (.*);

  task automatic sample(input string label, input integer tick);
    $display("SAMPLE %s %0d i_clk=%0b i_rst_n=%0b i_request_valid=%0b i_cache_ready=%0b i_cancel=%0b i_address=%08x i_wait=%0b i_future=%0b i_advance=%0b o_request_valid=%0b o_request_ready=%0b o_pending=%0b o_cache_valid=%0b o_preview_valid=%0b o_address=%08x future_issue=%0b future_preissued=%0b",
      label,tick,i_clk,i_rst_n,i_request_valid,i_cache_ready,i_cancel,i_address,i_wait,i_future,i_advance,o_request_valid,o_request_ready,o_pending,o_cache_valid,o_preview_valid,o_address,dut.future_issue,dut.future_preissued);
  endtask

  task automatic step(input string label, input string scenario, input integer number);
    #1;
    sample(scenario, 2*number-1);
    $display("%s PRE valid=%0b ready=%0b cancel=%0b req_v=%0b req_r=%0b cache_v=%0b pending=%0b preview=%0b addr=%08x future_issue=%0b future_preissued=%0b advance=%0b",
      label,i_request_valid,i_cache_ready,i_cancel,o_request_valid,o_request_ready,o_cache_valid,o_pending,o_preview_valid,o_address,dut.future_issue,dut.future_preissued,i_advance);
    @(posedge i_clk); #1;
    sample(scenario, 2*number);
    $display("%s POST req_v=%0b req_r=%0b pending=%0b cache_v=%0b preview=%0b addr=%08x future_issue=%0b future_preissued=%0b",
      label,o_request_valid,o_request_ready,o_pending,o_cache_valid,o_preview_valid,o_address,dut.future_issue,dut.future_preissued);
    @(negedge i_clk);
    if (number == 3) begin #1; sample(scenario, 7); end
  endtask

  task automatic reset_case(input string scenario);
    i_rst_n=0; i_request_valid=0; i_cache_ready=0; i_cancel=0;
    i_wait=0; i_future=0; i_advance=0; i_address=0;
    @(posedge i_clk); #1; sample(scenario, 0); @(negedge i_clk); i_rst_n=1;
  endtask

  initial begin
    reset_case("replace");
    i_request_valid=1; i_address=32'h100; step("replace1", "replace", 1);
    if (!o_pending || o_address != 32'h100) $fatal(1,"replace1");
    i_cache_ready=1; i_address=32'h200; #1;
    if (!o_cache_valid || !o_request_ready || o_address != 32'h100) $fatal(1,"replace handshake");
    step("replace2", "replace", 2);
    if (!o_pending || o_address != 32'h200) $fatal(1,"replace2");
    i_request_valid=0; step("replace3", "replace", 3);
    if (o_pending) $fatal(1,"replace3");

    reset_case("cancel");
    i_request_valid=1; i_address=32'h300; step("cancel1", "cancel", 1);
    if (!o_pending || o_address != 32'h300) $fatal(1,"cancel1");
    i_cancel=1; i_address=32'h400; #1;
    if (o_cache_valid || !o_request_ready) $fatal(1,"cancel suppression");
    step("cancel2", "cancel", 2);
    if (!o_pending || o_address != 32'h400) $fatal(1,"cancel2");
    i_cancel=0; i_request_valid=0; i_cache_ready=1; step("cancel3", "cancel", 3);
    if (o_pending) $fatal(1,"cancel3");

    reset_case("future");
    i_wait=1; i_future=1; i_address=32'h500; step("future1", "future", 1);
    if (!o_pending || !dut.future_preissued || o_address != 32'h500) $fatal(1,"future1");
    i_request_valid=1; i_advance=1; #1;
    if (o_request_valid || !o_request_ready || !o_cache_valid) $fatal(1,"future suppression");
    step("future2", "future", 2);
    if (!o_pending || dut.future_preissued || o_address != 32'h500 || o_request_ready || !dut.future_issue) $fatal(1,"future2");
    i_wait=0; i_future=0; i_advance=0; i_request_valid=0; i_cache_ready=1; step("future3", "future", 3);
    if (o_pending) $fatal(1,"future3");
    $display("PASS: replacement, cancellation, future request");
    $finish;
  end
endmodule
