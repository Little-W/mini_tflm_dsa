`timescale 1ns/1ps
module tb_rank_cache_cancel;
  import conv_im2col_pkg::*;
  logic clk=0,rst_n=0,configure=0,accept=0,request_valid=0;
  logic request_ready,capture_ready,cache_valid,pending,preview_valid,cancel;
  logic [31:0] address=0,request_address,request_index,request_epoch,request_progress;
  logic request_index_valid,request_geometry,request_event_first;
  logic [15:0] request_y;
  logic stage_ready,stage_valid,cache_ready,allow_cache=0;
  logic [162:0] stage_data;
  logic prepared_pending,active_pending,prepared_ready,single_word;
  logic disabled_cancel;
  logic [31:4] prepared_tag;
`ifdef PRECOMPUTE
  logic [31:4] capture_tag;
`endif
  logic cfg_valid=0,cfg_ready,cache_rsp_valid,cache_rsp_error,arvalid,rready;
  logic [63:0] cache_rsp_data;
  logic [31:0] araddr;
  logic [7:0] arlen;
  logic [2:0] arsize;
  logic [1:0] arburst;
  logic active=0;
  int beats=0,cycles=0,cancel_count=0,response_count=0,requests=0;
  conv_cfg_t cfg;
  always #5 clk=~clk;
  conv_im2col_request_pipeline #(.p_size(4),.p_count_width(3),.p_word_shift(4),
      .p_response_depth(2),.p_registered(1),.p_lookahead(0),.p_future_request(0)) request_pipe (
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
`ifdef PRECOMPUTE
    .o_capture_tag(capture_tag),
`endif
    .o_address(request_address),.o_index(request_index),.o_index_valid(request_index_valid),
    .o_geometry(request_geometry),.o_event_first(request_event_first),
    .o_epoch(request_epoch),.o_y(request_y),.o_progress(request_progress)
  );
  conv_descriptor_read_state #(.p_word_shift(4),.p_lanes(4),.p_narrow_lanes(4),.p_enabled(1)) descriptor (
    .i_clk(clk),.i_rst_n(rst_n),.i_configure(configure),.i_error(1'b0),
    .i_accept(accept),.i_commit(1'b0),.i_read_fire(accept),.i_read_candidate(1'b1),
    .i_response_consumed(1'b0),.i_prepared_valid(prepared_pending),
    .i_request_write(capture_ready),.i_request_pending(pending),
`ifdef PRECOMPUTE
    .i_capture_tag(capture_tag),.i_incoming_address(address),
`else
    .i_request_tag(request_address[31:4]),.i_incoming_address(address),
`endif
    .i_columns(32'd1),.i_one_row(1'b1),.i_narrow(1'b0),.i_input_s16(1'b0),
    .i_fast(1'b1),.i_padding(1'b0),.i_group_fits(1'b1),.i_word_hit(1'b0),
    .o_prepared_pending(prepared_pending),.o_active_pending(active_pending),
    .o_prepared_tag(prepared_tag),.o_prepared_word_ready(prepared_ready),
    .o_single_word(single_word),.o_request_cancel(cancel)
  );
  conv_descriptor_read_state #(.p_word_shift(4),.p_lanes(4),.p_narrow_lanes(4),.p_enabled(0)) disabled_descriptor (
    .i_clk(clk),.i_rst_n(rst_n),.i_configure(configure),.i_error(1'b0),
    .i_accept(accept),.i_commit(1'b0),.i_read_fire(accept),.i_read_candidate(1'b1),
    .i_response_consumed(1'b0),.i_prepared_valid(prepared_pending),
    .i_request_write(capture_ready),.i_request_pending(pending),
`ifdef PRECOMPUTE
    .i_capture_tag(capture_tag),.i_incoming_address(address),
`else
    .i_request_tag(request_address[31:4]),.i_incoming_address(address),
`endif
    .i_columns(32'd1),.i_one_row(1'b1),.i_narrow(1'b0),.i_input_s16(1'b0),
    .i_fast(1'b1),.i_padding(1'b0),.i_group_fits(1'b1),.i_word_hit(1'b0),
    .o_prepared_pending(),.o_active_pending(),.o_prepared_tag(),
    .o_prepared_word_ready(),.o_single_word(),.o_request_cancel(disabled_cancel)
  );
  conv_im2col_rank_stage #(.p_width(163)) rank_stage (
    .i_clk(clk),.i_rst_n(rst_n),.i_bypass(1'b1),.i_valid(cache_valid),.o_ready(stage_ready),
    .i_data({request_address,request_index,request_epoch,32'h80000000,request_progress,
             request_index_valid,request_geometry,request_event_first}),
    .o_valid(stage_valid),.i_ready(cache_ready && allow_cache),.o_data(stage_data)
  );
  conv_read_cache #(.SETS(4),.WAYS(2),.LINE_BYTES(16),.BUS_WIDTH(64),.READ_WIDTH(64),
      .DEMAND_DEPTH(2),.p_preview_request(1)) cache (
    .clk(clk),.rst_n(rst_n),.cfg_valid(cfg_valid),.cfg_ready(cfg_ready),
    .cfg_base(32'h1000),.cfg_bytes(32'h1000),.cfg_bypass(1'b0),.cfg_geometry(1'b0),
    .cfg_windowed(1'b1),.cfg_prefetch_enable(1'b0),
    .req_valid(stage_valid && allow_cache),.req_ready(cache_ready),
    .preview_valid(preview_valid),.preview_addr(request_address),
    .preview_index_valid(request_index_valid),.preview_index(request_index),
    .req_addr(stage_data[162:131]),.req_geometry(stage_data[1]),.req_event_first(stage_data[0]),
    .req_window_index_valid(stage_data[2]),.req_window_index(stage_data[130:99]),
    .req_window_epoch(stage_data[98:67]),.req_window_rank(stage_data[66:35]),
    .req_window_progress(stage_data[34:3]),
    .hint_valid(1'b0),.hint_next(32'hffff_ffff),.hint_pending(),
    .rsp_valid(cache_rsp_valid),.rsp_ready(1'b1),.rsp_data(cache_rsp_data),.rsp_error(cache_rsp_error),
    .rsp_success(),.rsp_failure(),.arvalid(arvalid),.arready(1'b1),.araddr(araddr),
    .arlen(arlen),.arsize(arsize),.arburst(arburst),.rvalid(active),.rready(rready),
    .rdata(64'h123456789abcdef0),.rresp(2'b00),.rlast(beats==1),.prefetch_valid(1'b0),
    .prefetch_ready(),.prefetch_addr(0),.prefetch_window_index_valid(1'b0),
    .prefetch_window_index(0),.prefetch_window_epoch(0),.prefetch_window_rank(0),
    .prefetch_next_fragment(1'b0),.prefetch_ref_valid(1'b0),.prefetch_ref_addr(0),
    .prefetch_ref_index_valid(1'b0),.prefetch_ref_index(0),.prefetch_ref_epoch(0)
  );
  always @(posedge clk) begin
    if (rst_n) begin
      cycles<=cycles+1;
      if(disabled_cancel !== 1'b0)$fatal(1,"disabled cancellation active");
      if(cancel) cancel_count<=cancel_count+1;
      if(cache_rsp_valid) begin response_count<=response_count+1;if(cache_rsp_error)$fatal(1,"cache response failed");end
      if(arvalid) begin
        if(active)$fatal(1,"overlapping memory reads");
        active<=1;beats<=int'(arlen)+1;requests<=requests+1;
      end else if(active && rready) begin
        beats<=beats-1;if(beats==1)active<=0;
      end
    end
  end
  always @(negedge clk) if(rst_n) begin
    $display("CANCEL_TRACE %0d %b %b %b %b %b %b %b %h %b %h %b %b %0d",
      cycles,cancel,pending,cache_valid,stage_valid,stage_ready,cache_ready,cache_rsp_valid,
      cache_rsp_data,arvalid,araddr,rready,active,beats);
    $display("CACHE_TRACE %0d %h %b %b %b %h %h %h %b %h",cycles,stage_data,
      cache.g_window.u_window.spec_read_conflict,cache.g_window.u_window.ram_ren,
      cache.g_window.u_window.ram_wen,cache.g_window.u_window.lookup_read_set,
      cache.g_window.u_window.lookup_read_word,cache.g_window.u_window.speculative_address,
      cache.g_window.u_window.u_request_path.read_result_valid,
      cache.g_window.u_window.u_request_path.work_request);
  end
  initial begin
    cfg='0;repeat(2)@(negedge clk);rst_n=1;
    cfg_valid=1;while(!cfg_ready)@(negedge clk);@(negedge clk);cfg_valid=0;
    repeat(3)@(negedge clk);
    address=32'h1234;accept=1;request_valid=1;
    @(negedge clk);if(!prepared_pending || !pending)$fatal(1,"first request missing");
    @(negedge clk);accept=0;request_valid=0;
    if(!cancel || !pending || cache_valid)$fatal(1,"duplicate not cancelled");
    address=32'h1456;accept=1;request_valid=1;
    @(negedge clk);accept=0;request_valid=0;
    if(!pending || cancel || request_address!=32'h1456 || !stage_valid)
      $fatal(1,"simultaneous cancellation and capture failed");
    repeat(3) begin
      @(negedge clk);
      if(!pending || cancel || request_address!=32'h1456 || !stage_valid)
        $fatal(1,"stalled request changed");
    end
    allow_cache=1;
    for(int n=0;n<1000 && response_count<2;n++)@(negedge clk);
    repeat(10)@(negedge clk);
    if(cancel_count==0 || response_count!=2 || requests!=2)$fatal(1,"coverage mismatch");
    $display("RANK_CACHE_CANCEL_PASS cancels=%0d responses=%0d requests=%0d",cancel_count,response_count,requests);
    $finish;
  end
endmodule
