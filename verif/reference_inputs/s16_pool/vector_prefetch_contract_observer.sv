`ifndef SYNTHESIS
// 用真实向量请求、输入槽位消费和输出位置验证预取所有权。
module vector_prefetch_contract_observer #(
  parameter int p_tile=16,p_window_lanes=8
) (
  input wire logic clk,rst_n,
  input wire logic [31:0] state, position, request_position,
  input wire logic pool,global_pool,state_failed,
  input wire logic [p_tile-1:0] active_mask,
  input wire logic request_fire,
  input wire logic [1:0] request_slot,
  input wire logic response_fire,
  input wire logic [1:0] response_slot,
  input wire logic [31:0] response_column,
  input wire logic [p_window_lanes-1:0] response_mask,
  input wire logic response_last,response_error,consume_fire,
  input wire logic [1:0] consume_slot
);
  import vector_engine_control_pkg::*;
  logic consume_ok,fault;
  int unsigned requests, completions, consumed, future_requests, tails;
  s16_prefetch_coverage #(.p_channels(p_tile),.p_lanes(p_window_lanes)) u_prefetch (
    .clk(clk),.rst_n(rst_n),.i_flush(state_failed || state==32'(CHECK) || state==32'(TILE_INIT)),
    .i_request_fire(pool && !global_pool && request_fire),.i_request_slot(request_slot),
    .i_request_position(request_position),.i_active(active_mask),
    .i_response_fire(pool && !global_pool && response_fire),.i_response_slot(response_slot),
    .i_response_column(response_column),.i_response_mask(response_mask),
    .i_response_last(response_last),.i_response_error(response_error),
    .i_consume_fire(pool && !global_pool && consume_fire),.i_consume_slot(consume_slot),
    .i_consume_position(position),.o_consume_ok(consume_ok),.o_fault(fault));
  always @(posedge clk) begin
    if(!rst_n) begin requests<=0;completions<=0;consumed<=0;future_requests<=0;tails<=0; end
    else begin
      if(pool && !global_pool && request_fire) begin
        requests<=requests+1;
        if(request_position!=position) future_requests<=future_requests+1;
        if(active_mask!={p_tile{1'b1}}) tails<=tails+1;
      end
      if(pool && !global_pool && response_fire && response_last) completions<=completions+1;
      if(pool && !global_pool && consume_fire) begin
        if(!consume_ok) $fatal(1,"消费槽位的覆盖或输出位置不匹配");
        consumed<=consumed+1;
      end
      if(fault && !state_failed) $fatal(1,"空间预取槽位所有权发生故障");
    end
  end
  final $display("POOL_PREFETCH requests=%0d completions=%0d consumed=%0d future=%0d tails=%0d",
      requests,completions,consumed,future_requests,tails);
endmodule

bind vector_engine vector_prefetch_contract_observer #(.p_tile(TILE),.p_window_lanes(WINDOW_LANES))
u_prefetch_contract (
  .clk(clk),.rst_n(rst_n),.state(32'(state)),.position(position),.request_position(win_req_p0),
  .pool(avg_pool || max_pool || min_pool),.global_pool(global_pool),.state_failed(state_failed),
  .active_mask(active_lane_mask),.request_fire(win_req_valid && win_req_ready),.request_slot(win_req_tag),
  .response_fire(win_rsp_valid && win_rsp_ready),.response_slot(win_rsp_tag),.response_column(win_rsp_col),
  .response_mask(win_rsp_mask),.response_last(win_rsp_last),.response_error(win_rsp_error),
  .consume_fire(state_compute_commit && compute_group_last_q),.consume_slot(read_bank)
);
`endif
