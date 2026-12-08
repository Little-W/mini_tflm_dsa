`timescale 1ns/1ps
module tb_capture_cancel;
  import conv_im2col_pkg::*;
  logic clk=0,rst_n=0,configure=0,stream=0,row_eligible=0,request_valid=0,cache_ready=1,cancel=0;
  logic [31:0] address=32'h1110;
  logic request_ready,capture_ready,cache_valid,pending,preview_valid;
  logic [31:4] capture_tag;
  logic [31:0] saved_address;
  conv_cfg_t cfg;
  int checks=0;
  always #5 clk=~clk;
  conv_im2col_request_pipeline #(.p_size(16),.p_count_width(5),.p_word_shift(4),
      .p_response_depth(2),.p_registered(1),.p_lookahead(1),.p_future_request(0)) dut (
    .i_clk(clk),.i_rst_n(rst_n),.i_configure(configure),.i_error(1'b0),
    .i_response_failure(1'b0),.i_tile_commit(1'b0),.i_configuration(cfg),
    .i_request_valid(request_valid),.i_cache_ready(cache_ready),.i_cancel(cancel),
    .i_address(address),.i_pixel(32'h25),.i_index_reference(32'h25),.i_short_pixel(1'b0),
    .i_index_shift(5'd0),.i_index_valid(1'b1),.i_geometry(1'b0),.i_event_first(1'b0),
    .i_epoch(32'd0),.i_y(16'd0),.i_progress(32'd0),.i_stream(stream),.i_wait(1'b0),
    .i_future(1'b0),.i_advance(1'b0),.i_row_eligible(row_eligible),.i_row_wrap(1'b0),
    .i_narrow(1'b0),.i_past_active(1'b0),.i_row(5'd0),.i_rows(5'd4),.i_column(5'd0),
    .i_columns(5'd16),.i_active_columns(5'd16),.i_channel(16'd0),.i_initial_channel(16'd0),
    .i_next_row(5'd1),.i_next_input_x(16'd1),.i_output_x(16'd0),
    .i_seed_address(32'h2000),.i_seed_pixel(32'h100),
    .o_request_valid(),.o_request_ready(request_ready),.o_capture_ready(capture_ready),
    .o_cache_valid(cache_valid),.o_pending(pending),.o_preview_valid(preview_valid),
    .o_capture_tag(capture_tag),.o_address(saved_address),.o_index(),.o_index_valid(),
    .o_geometry(),.o_event_first(),.o_epoch(),.o_y(),.o_progress()
  );
  task automatic check(input bit condition,input string message);
    checks++;if(!condition)$fatal(1,"%s",message);
  endtask
  initial begin
    cfg='0;cfg.input_base=32'h1000;cfg.input_c=16;cfg.group_c=16;cfg.group_offset=0;
    cfg.stride_w=1;cfg.input_w=16;cfg.output_w=16;
    repeat(2)@(negedge clk);rst_n=1;request_valid=1;#1;
    check(capture_ready && capture_tag==28'h111,"normal address tag");
    @(negedge clk);#1;check(saved_address==32'h1110,"normal address captured");
    request_valid=0;stream=1;row_eligible=1;#1;
    check(dut.lookahead_issue && !dut.lookahead_continuing && capture_tag==28'h200,"lookahead seed tag");
    @(negedge clk);#1;
    check(saved_address==32'h2000 && dut.lookahead_issue && dut.lookahead_continuing,"seed captured and lookahead continues");
    check(capture_tag==28'h201,"lookahead incremented tag");
    @(negedge clk);#1;check(saved_address==32'h2010,"incremented address captured");
    cache_ready=0;#1;check(!capture_ready && capture_tag==28'h202,"next tag presented during stall");
    repeat(2) begin @(negedge clk);#1;check(saved_address==32'h2010 && !capture_ready,"address held during stall");end
    cancel=1;#1;check(capture_ready && capture_tag==28'h202,"cancel permits lookahead capture");
    @(negedge clk);cancel=0;#1;check(saved_address==32'h2020,"lookahead captured with cancellation");
    cache_ready=1;
    configure=1;@(negedge clk);configure=0;stream=0;row_eligible=0;request_valid=0;
    @(negedge clk);#1;check(!dut.lookahead_active,"configuration clears lookahead");
    $display("CAPTURE_CANCEL_PASS checks=%0d",checks);$finish;
  end
endmodule
