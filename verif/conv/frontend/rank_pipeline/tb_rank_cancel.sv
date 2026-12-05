`timescale 1ns/1ps
module tb_rank_cancel;
  import conv_im2col_pkg::*;
  logic clk=0,rst_n=0,configure=0,accept=0,request_valid=0;
  logic request_ready,capture_ready,cache_valid,pending,preview_valid,cancel;
  logic [31:0] address=0,request_address,request_index,request_epoch,request_progress;
  logic request_index_valid,request_geometry,request_event_first;
  logic [15:0] request_y;
  logic stage_ready,stage_valid,stage_downstream_ready=0;
  logic [162:0] stage_data;
  logic prepared_pending,active_pending,prepared_ready,single_word;
  logic [31:4] prepared_tag;
  conv_cfg_t cfg;
  int checks=0;
  always #5 clk=~clk;

  conv_im2col_request_pipeline #(.p_size(4),.p_count_width(3),.p_word_shift(4),
      .p_response_depth(1),.p_registered(1),.p_lookahead(0),.p_future_request(0)) request_pipe (
    .i_clk(clk),.i_rst_n(rst_n),.i_configure(configure),.i_error(1'b0),
    .i_response_failure(1'b0),.i_tile_commit(1'b0),.i_configuration(cfg),
    .i_request_valid(request_valid),.i_cache_ready(stage_ready),.i_cancel(cancel),
    .i_address(address),.i_pixel(address),.i_index_reference(address),
    .i_short_pixel(1'b0),.i_index_shift(5'd0),.i_index_valid(1'b1),
    .i_geometry(1'b0),.i_event_first(1'b0),.i_epoch(32'h55),.i_y(16'd0),.i_progress(32'd5),
    .i_stream(1'b0),.i_wait(1'b0),.i_future(1'b0),.i_advance(1'b0),
    .i_row_eligible(1'b0),.i_row_wrap(1'b0),.i_narrow(1'b0),.i_past_active(1'b0),
    .i_row(3'd0),.i_rows(3'd1),.i_column(3'd0),.i_columns(3'd1),.i_active_columns(3'd1),
    .i_channel(16'd0),.i_initial_channel(16'd0),.i_next_row(3'd0),.i_next_input_x(16'd0),
    .i_output_x(16'd0),.i_seed_address(32'd0),.i_seed_pixel(32'd0),
    .o_request_valid(),.o_request_ready(request_ready),.o_capture_ready(capture_ready),
    .o_cache_valid(cache_valid),.o_pending(pending),.o_preview_valid(preview_valid),
    .o_address(request_address),.o_index(request_index),.o_index_valid(request_index_valid),
    .o_geometry(request_geometry),.o_event_first(request_event_first),
    .o_epoch(request_epoch),.o_y(request_y),.o_progress(request_progress)
  );
  conv_descriptor_read_state #(.p_word_shift(4),.p_lanes(4),.p_narrow_lanes(4),.p_enabled(1)) descriptor (
    .i_clk(clk),.i_rst_n(rst_n),.i_configure(configure),.i_error(1'b0),
    .i_accept(accept),.i_commit(1'b0),.i_read_fire(accept),.i_read_candidate(1'b1),
    .i_response_consumed(1'b0),.i_prepared_valid(prepared_pending),
    .i_request_write(capture_ready),.i_request_pending(pending),
    .i_request_tag(request_address[31:4]),.i_incoming_address(address),
    .i_columns(32'd1),.i_one_row(1'b1),.i_narrow(1'b0),.i_input_s16(1'b0),
    .i_fast(1'b1),.i_padding(1'b0),.i_group_fits(1'b1),.i_word_hit(1'b0),
    .o_prepared_pending(prepared_pending),.o_active_pending(active_pending),
    .o_prepared_tag(prepared_tag),.o_prepared_word_ready(prepared_ready),
    .o_single_word(single_word),.o_request_cancel(cancel)
  );
  conv_im2col_rank_stage #(.p_width(163)) rank_stage (
    .i_clk(clk),.i_rst_n(rst_n),.i_bypass(1'b0),.i_valid(cache_valid),.o_ready(stage_ready),
    .i_data({request_address,request_index,request_epoch,32'h80000000,request_progress,
             request_index_valid,request_geometry,request_event_first}),
    .o_valid(stage_valid),.i_ready(stage_downstream_ready),.o_data(stage_data)
  );
  task automatic check(input bit condition,input string message);
    checks++;
    if(!condition) $fatal(1,"%s",message);
  endtask
  initial begin
    cfg='0;
    repeat(2) @(negedge clk);rst_n=1;
    address=32'h1234;accept=1;request_valid=1;
    @(negedge clk);
    check(pending && request_address==32'h1234 && prepared_pending,"first request captured");
    check(single_word,"first descriptor single word");
    address=32'h1234;
    @(negedge clk);
    accept=0;request_valid=0;
    check(stage_valid && stage_data[162:131]==32'h1234,"first request entered rank stage");
    check(cancel && pending && !cache_valid,"duplicate descriptor must be cancelled");
    check(!stage_ready,"backpressure must retain first request");
    @(negedge clk);
    check(stage_valid && stage_data[162:131]==32'h1234 && !pending,"cancel must not discard prior request");
    check(!(~pending && ~stage_valid),"configuration must wait for rank stage");
    stage_downstream_ready=1;
    @(negedge clk);
    check(!stage_valid && !pending,"request drain must complete before configuration");
    configure=1;
    @(negedge clk);configure=0;
    check(!prepared_pending && !stage_valid,"new configuration must clear descriptor state");
    repeat(2) @(negedge clk);
    check(!stage_valid && !pending,"cancelled request must not reappear");
    $display("RANK_CANCEL_PASS checks=%0d",checks);
    $finish;
  end
endmodule
