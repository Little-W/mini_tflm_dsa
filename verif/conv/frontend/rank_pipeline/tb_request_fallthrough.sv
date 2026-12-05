`timescale 1ns/1ps
module tb_request_fallthrough;
  import conv_im2col_pkg::*;
  logic clk=0,rst_n=0,valid=0,cache_ready=0,cancel=0,prepared=0,commit=0,configure=0;
  logic stream=0,wait_word=0,future=0,row_eligible=0;
  logic direct,consumed,pending,cache_valid,ready,capture;
  logic [31:0] address=0,saved_address;
  conv_cfg_t cfg;
  int checks=0;
  always #5 clk=~clk;
  assign consumed=direct && cache_ready;
  conv_im2col_request_pipeline #(.p_size(4),.p_count_width(3),.p_word_shift(4),
      .p_response_depth(2),.p_registered(1),.p_lookahead(0),.p_future_request(0)) dut (
    .i_clk(clk),.i_rst_n(rst_n),.i_configure(configure),.i_error(1'b0),
    .i_response_failure(1'b0),.i_tile_commit(commit),.i_configuration(cfg),
    .i_request_valid(valid),.i_cache_ready(cache_ready),.i_cancel(cancel),
    .i_direct_consumed(consumed),.i_prepared_valid(prepared),.i_config_valid(configure),
    .i_direct_valid(valid && !wait_word && !stream),
    .i_address(address),.i_pixel(address),.i_index_reference(address),
    .i_short_pixel(1'b0),.i_index_shift(5'd0),.i_index_valid(1'b1),
    .i_geometry(1'b0),.i_event_first(1'b0),.i_epoch(32'h55),.i_y(16'd0),.i_progress(32'd5),
    .i_stream(stream),.i_wait(wait_word),.i_future(future),.i_advance(1'b0),
    .i_row_eligible(row_eligible),.i_row_wrap(1'b0),.i_narrow(1'b0),.i_past_active(1'b0),
    .i_row(3'd0),.i_rows(3'd1),.i_column(3'd0),.i_columns(3'd1),.i_active_columns(3'd1),
    .i_channel(16'd0),.i_initial_channel(16'd0),.i_next_row(3'd0),.i_next_input_x(16'd0),
    .i_output_x(16'd0),.i_seed_address(32'd0),.i_seed_pixel(32'd0),
    .o_request_valid(),.o_request_ready(ready),.o_capture_ready(capture),
    .o_cache_valid(cache_valid),.o_direct_eligible(direct),.o_pending(pending),.o_preview_valid(),
    .o_address(saved_address),.o_index(),.o_index_valid(),.o_geometry(),.o_event_first(),
    .o_epoch(),.o_y(),.o_progress()
  );
  initial begin
    cfg='0;cfg.windowed=1;
    repeat(2) @(negedge clk);
    rst_n=1;valid=1;cache_ready=1;address=32'h1000;#1;
    if(!direct || pending || !ready) $fatal(1,"direct request not eligible");checks++;
    @(negedge clk);#1;
    if(pending || !direct) $fatal(1,"direct transfer was retained");checks++;
    cache_ready=0;address=32'h2000;#1;
    if(!direct || consumed) $fatal(1,"stalled request did not enter storage");checks++;
    @(negedge clk);address=32'h3000;#1;
    if(!pending || !cache_valid || direct || saved_address!=32'h2000) $fatal(1,"stalled request changed");checks++;
    repeat(3) begin @(negedge clk);#1;if(saved_address!=32'h2000 || !pending) $fatal(1,"stall stability");end
    cache_ready=1;#1;
    if(direct || !cache_valid) $fatal(1,"saved request lost priority");checks++;
    @(negedge clk);valid=0;#1;
    if(!pending || saved_address!=32'h3000) $fatal(1,"simultaneous replacement failed");checks++;
    @(negedge clk);#1;if(pending) $fatal(1,"request did not drain");checks++;
    prepared=1;valid=1;address=32'h4000;#1;
    if(direct) $fatal(1,"prepared descriptor bypassed cancellation");checks++;
    @(negedge clk);valid=0;prepared=0;#1;
    if(!pending || saved_address!=32'h4000) $fatal(1,"prepared request not retained");checks++;
    @(negedge clk);cfg.windowed=0;valid=1;address=32'h5000;#1;
    if(direct) $fatal(1,"non-window mode bypassed");checks++;
    @(negedge clk);valid=0;#1;
    if(!pending || saved_address!=32'h5000) $fatal(1,"non-window request not registered");checks++;
    @(negedge clk);#1;if(pending) $fatal(1,"non-window request did not drain");checks++;
    cfg.windowed=1;valid=1;configure=1;#1;
    if(direct) $fatal(1,"configuration did not block direct request");checks++;
    configure=0;commit=1;#1;
    if(direct) $fatal(1,"descriptor commit did not block direct request");checks++;
    commit=0;cancel=1;#1;
    if(direct) $fatal(1,"cancellation did not block direct request");checks++;
    cancel=0;future=1;wait_word=0;#0.1;
    if(!direct) $fatal(1,"ordinary request was blocked by future selection");checks++;
    wait_word=1;#0.1;
    if(direct) $fatal(1,"future request did not retain its ownership");checks++;
    wait_word=0;future=0;row_eligible=1;stream=0;#0.1;
    if(!direct) $fatal(1,"inactive row candidate blocked ordinary request");checks++;
    stream=1;#0.1;
    if(direct) $fatal(1,"active row candidate did not block direct request");checks++;
    $display("REQUEST_FALLTHROUGH_PASS checks=%0d",checks);$finish;
  end
endmodule
