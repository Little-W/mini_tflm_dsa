`ifndef SYNTHESIS
// 在真实向量引擎上检查池化位置覆盖、活动通道计算次数和原始读取有效位。
module vector_pool_contract_observer #(
  parameter int p_tile=16, p_pe_count=8, p_window_lanes=8, p_bus_bytes=8,
  parameter int p_index_width=$clog2(p_tile+p_pe_count+1)
) (
  input wire logic clk, rst_n,
  input wire logic [31:0] state,
  input wire logic average_pool, max_pool, min_pool, global_pool, state_failed,
  input wire logic [p_tile-1:0] active_mask,
  input wire logic [p_index_width-1:0] compute_index,
  input wire logic [31:0] valid_taps,
  input wire logic win_req_fire,
  input wire logic [1:0] win_req_tag,
  input wire logic win_rsp_fire,
  input wire logic [1:0] win_rsp_tag,
  input wire logic [31:0] win_rsp_col,
  input wire logic [p_window_lanes-1:0] win_rsp_mask,
  input wire logic win_rsp_last, win_rsp_error,
  input wire logic pool_response_fire,
  input wire logic [$clog2(p_bus_bytes):0] pool_beat_count,
  input wire logic rd_valid [p_bus_bytes]
);
  import vector_engine_control_pkg::*;
  logic coverage_valid, coverage_error, protocol_error;
  logic [1:0] coverage_slot;
  logic expected_response_error;
  int unsigned lane_visits[p_tile];
  int unsigned spatial_checks, global_checks, partial_checks, coverage_checks, raw_checks;
  wire pool = average_pool || max_pool || min_pool;
  s16_window_coverage #(.p_channels(p_tile),.p_lanes(p_window_lanes)) u_coverage (
    .clk(clk),.rst_n(rst_n),.i_flush(state_failed || state==32'(CHECK) || state==32'(TILE_INIT)),
    .i_request_fire(pool && !global_pool && win_req_fire),.i_request_slot(win_req_tag),
    .i_active(active_mask),.i_response_fire(pool && !global_pool && win_rsp_fire),
    .i_response_slot(win_rsp_tag),.i_column(win_rsp_col),.i_mask(win_rsp_mask),
    .i_last(win_rsp_last),.i_response_error(win_rsp_error),.o_done_valid(coverage_valid),
    .o_done_slot(coverage_slot),.o_done_error(coverage_error),.o_protocol_error(protocol_error));
  always @(posedge clk) begin
    if (!rst_n) begin
      spatial_checks<=0;global_checks<=0;partial_checks<=0;coverage_checks<=0;raw_checks<=0;
      expected_response_error<=0;
      for(int lane=0;lane<p_tile;lane++) lane_visits[lane]<=0;
    end else begin
      if (win_rsp_fire && win_rsp_last) expected_response_error<=win_rsp_error;
      if (coverage_valid && !expected_response_error && !state_failed) begin
        if(coverage_error || protocol_error) $fatal(1,"合法窗口响应未完整覆盖活动通道");
        coverage_checks<=coverage_checks+1;
      end
      if (pool && state==32'(OUTPUT_INIT))
        for(int lane=0;lane<p_tile;lane++) lane_visits[lane]<=0;
      else if(pool && state==32'(EXECUTE_COMMIT))
        for(int lane=0;lane<p_tile;lane++)
          if(active_mask[lane] && (lane/p_pe_count)==(32'(compute_index)/p_pe_count))
            lane_visits[lane]<=lane_visits[lane]+1;
      if (pool && state==32'(QUANT_INIT)) begin
        for(int lane=0;lane<p_tile;lane++)
          if(active_mask[lane] && lane_visits[lane] != valid_taps)
            $fatal(1,"活动通道的位置计数不一致 lane=%0d actual=%0d expected=%0d",lane,lane_visits[lane],valid_taps);
        if(global_pool) global_checks<=global_checks+1;
        else spatial_checks<=spatial_checks+1;
        if(active_mask != {p_tile{1'b1}}) partial_checks<=partial_checks+1;
      end
      if (pool && global_pool && pool_response_fire) begin
        for(int lane=0;lane<p_bus_bytes;lane++)
          if(lane < int'(pool_beat_count) && rd_valid[lane] !== 1'b1)
            $fatal(1,"池化原始响应有效位不符合当前行长度 lane=%0d",lane);
        raw_checks<=raw_checks+1;
      end
    end
  end
  final $display("POOL_CONTRACT spatial=%0d global=%0d partial=%0d coverage=%0d raw=%0d",
      spatial_checks,global_checks,partial_checks,coverage_checks,raw_checks);
endmodule

bind vector_engine vector_pool_contract_observer #(
  .p_tile(TILE),.p_pe_count(PE_COUNT),.p_window_lanes(WINDOW_LANES),.p_bus_bytes(BUS_WIDTH/8)
) u_pool_contract (
  .clk(clk),.rst_n(rst_n),.state(32'(state)),.average_pool(avg_pool),.max_pool(max_pool),.min_pool(min_pool),
  .global_pool(global_pool),.state_failed(state_failed),.active_mask(active_lane_mask),
  .compute_index(compute_index),.valid_taps(32'(valid_taps)),
  .win_req_fire(win_req_valid && win_req_ready),.win_req_tag(win_req_tag),
  .win_rsp_fire(win_rsp_valid && win_rsp_ready),.win_rsp_tag(win_rsp_tag),.win_rsp_col(win_rsp_col),
  .win_rsp_mask(win_rsp_mask),.win_rsp_last(win_rsp_last),.win_rsp_error(win_rsp_error),
  .pool_response_fire(pool_response_fire),.pool_beat_count(pool_beat_count),.rd_valid(rd_valid)
);
`endif
