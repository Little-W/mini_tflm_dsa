`timescale 1ns/1ps
module rank_trace (
  input wire logic clk, rst_n, pred_start, pred_done, line_hint_valid, cache_hint_pending,
  input wire logic request_pending, request_cancel, cache_port_valid, rank_stage_ready,
  input wire logic rank_stage_valid, cache_port_ready, cache_fire, cache_geometry, cache_first,
  input wire logic cfg_valid, cfg_ready, wr_valid, wr_ready,
  input wire logic [31:0] line_hint_rank, cache_address, stage_address, stage_index,
  input wire logic [31:0] stage_epoch, stage_rank, stage_progress,
  input wire logic [31:0] input_address, input_index, input_epoch, input_rank, input_progress,
  input wire logic [31:0] configured_base,
  input wire logic [15:0] configured_width, configured_channels, configured_group_offset,
  input wire logic configured_s16,
  input wire logic stage_geometry, stage_first, stage_index_valid,
  input wire logic input_geometry, input_first, input_index_valid,
  input wire logic [34:0] iy, ix,
  input wire logic [31:0] channel
);
  longint unsigned cycle_count=0, starts=0, completions=0, stage_stalls=0;
  longint unsigned cache_events=0, early_events=0, cancellations=0, configurations=0, output_stalls=0;
  longint unsigned starts_during_stage_stall=0;
  longint unsigned matching_owner=0, mismatching_owner=0, missing_owner=0;
  logic stalled_q=0;
  logic [162:0] stalled_payload_q;
  logic owner_valid=0;
  logic [31:0] owner_line;
  always @(posedge clk) begin
    cycle_count <= cycle_count + 1;
    if (rst_n) begin
      if (stalled_q && (!rank_stage_valid ||
          {stage_address,stage_index,stage_epoch,stage_rank,stage_progress,
           stage_index_valid,stage_geometry,stage_first} !== stalled_payload_q))
        $fatal(1,"rank request changed while cache was stalled");
      stalled_q <= rank_stage_valid && !cache_port_ready;
      if (rank_stage_valid && !cache_port_ready)
        stalled_payload_q <= {stage_address,stage_index,stage_epoch,stage_rank,stage_progress,
                              stage_index_valid,stage_geometry,stage_first};
      if (pred_start) starts <= starts + 1;
      if (pred_start) begin
        owner_line <= (configured_base +
            (((32'(iy)*32'(configured_width)+32'(ix))*32'(configured_channels) +
              32'(configured_group_offset)+channel) << configured_s16)) >> 4;
        owner_valid <= 1'b1;
      end
      if (cfg_valid && cfg_ready) owner_valid <= 1'b0;
      if (cache_fire && cache_geometry && cache_first) begin
        if (!owner_valid) missing_owner <= missing_owner + 1;
        else if (cache_address[31:4] != owner_line[27:0]) mismatching_owner <= mismatching_owner + 1;
        else matching_owner <= matching_owner + 1;
      end
      if (pred_start && rank_stage_valid && !cache_port_ready)
        starts_during_stage_stall <= starts_during_stage_stall + 1;
      if (pred_done) completions <= completions + 1;
      if (rank_stage_valid && !cache_port_ready) stage_stalls <= stage_stalls + 1;
      if (cache_fire && cache_geometry && cache_first) cache_events <= cache_events + 1;
      if (rank_stage_valid && stage_geometry && stage_first && !line_hint_valid && !cache_hint_pending)
        early_events <= early_events + 1;
      if (request_cancel) cancellations <= cancellations + 1;
      if (cfg_valid && cfg_ready) configurations <= configurations + 1;
      if (wr_valid && !wr_ready) output_stalls <= output_stalls + 1;
      if (pred_start || pred_done || request_cancel ||
          (cache_port_valid && rank_stage_ready && input_geometry) ||
          (cache_fire && cache_geometry && cache_first))
        $display("RANK_TRACE cycle=%0d start=%0b done=%0b hint_valid=%0b hint=%08x hint_pending=%0b cancel=%0b first_pending=%0b input_valid=%0b input_addr=%08x input_index=%08x input_index_valid=%0b input_epoch=%08x input_rank=%08x input_progress=%08x input_geometry=%0b input_first=%0b stage_valid=%0b stage_ready=%0b cache_ready=%0b stage_addr=%08x stage_index=%08x stage_index_valid=%0b stage_epoch=%08x stage_rank=%08x stage_progress=%08x stage_geometry=%0b stage_first=%0b cache_fire=%0b cache_addr=%08x cache_geometry=%0b cache_first=%0b iy=%0d ix=%0d channel=%0d",
                 cycle_count,pred_start,pred_done,line_hint_valid,line_hint_rank,cache_hint_pending,
                 request_cancel,request_pending,cache_port_valid,input_address,input_index,input_index_valid,
                 input_epoch,input_rank,input_progress,input_geometry,input_first,
                 rank_stage_valid,rank_stage_ready,cache_port_ready,
                 stage_address,stage_index,stage_index_valid,stage_epoch,stage_rank,stage_progress,
                 stage_geometry,stage_first,cache_fire,cache_address,cache_geometry,cache_first,iy,ix,channel);
    end else begin stalled_q <= 1'b0;owner_valid <= 1'b0;end
  end
  final $display("RANK_TRACE_SUMMARY starts=%0d completions=%0d stage_stall_cycles=%0d starts_during_stage_stall=%0d cache_events=%0d matching_owner=%0d mismatching_owner=%0d missing_owner=%0d early_cycles=%0d cancellations=%0d configurations=%0d output_stall_cycles=%0d",
                 starts,completions,stage_stalls,starts_during_stage_stall,cache_events,matching_owner,mismatching_owner,missing_owner,early_events,cancellations,configurations,output_stalls);
endmodule

bind conv_im2col_frontend rank_trace u_rank_trace (
  .clk(clk),.rst_n(rst_n),.pred_start(pred_start),.pred_done(pred_done),
  .line_hint_valid(line_hint_valid),.line_hint_rank(line_hint_rank),.cache_hint_pending(cache_hint_pending),
  .request_pending(request_pending),.request_cancel(request_cancel),.cache_port_valid(cache_port_valid),
  .rank_stage_ready(rank_stage_ready),.rank_stage_valid(rank_stage_valid),.cache_port_ready(cache_port_ready),
  .stage_address(rank_request.address),.stage_index(rank_request.index),.stage_index_valid(rank_request.index_valid),
  .stage_epoch(rank_request.epoch),.stage_rank(rank_request.rank),.stage_progress(rank_request.progress),
  .stage_geometry(rank_request.geometry),.stage_first(rank_request.event_first),
  .input_address(REGISTER_CACHE_REQUEST ? request_addr_q : cache_req_addr),
  .input_index(REGISTER_CACHE_REQUEST ? request_index_q : req_index),
  .input_index_valid(REGISTER_CACHE_REQUEST ? request_index_valid_q : req_index_valid),
  .input_epoch(REGISTER_CACHE_REQUEST ? request_epoch_q : req_epoch),.input_rank(request_rank),
  .input_progress(REGISTER_CACHE_REQUEST ? request_progress_q : request_output_y),
  .input_geometry(REGISTER_CACHE_REQUEST ? request_geometry_q : geometry_tile),
  .input_first(REGISTER_CACHE_REQUEST ? request_event_first_q :
               (geometry_tile && cache_req_addr[3:0] == 4'd0)),
  .configured_base(c.input_base),.configured_width(c.input_w),.configured_channels(c.input_c),
  .configured_group_offset(c.group_offset),.configured_s16(c.input_s16),
  .cache_fire(u_cache.g_window.u_window.req_fire),
  .cache_address(u_cache.g_window.u_window.work_request.address),
  .cache_geometry(u_cache.g_window.u_window.processing_request.geometry),
  .cache_first(u_cache.g_window.u_window.processing_request.event_first),
  .cfg_valid(cfg_valid),.cfg_ready(cfg_ready),.wr_valid(wr_valid),.wr_ready(wr_ready),
  .iy(iy),.ix(ix),.channel(ch)
);
