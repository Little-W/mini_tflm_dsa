`ifndef SYNTHESIS
// 影子连接真实空间池化控制、响应和累加器，逐通道核对完成器。
module vector_spatial_adapter_observer #(
  parameter int p_tile=16, p_window_lanes=8, p_tap_width=9
) (
  input wire logic clk,rst_n,
  input wire logic [31:0] state,
  input wire logic average_pool,max_pool,global_pool,state_failed,
  input wire logic [p_tile-1:0] active_mask,
  input wire logic [p_tap_width-1:0] valid_taps,
  input wire logic signed [31:0] accum [p_tile],
  input wire logic signed [31:0] activation_min,activation_max,
  input wire logic win_req_fire,
  input wire logic [1:0] win_req_tag,
  input wire logic win_rsp_fire,
  input wire logic [1:0] win_rsp_tag,
  input wire logic [31:0] win_rsp_col,
  input wire logic [p_window_lanes-1:0] win_rsp_mask,
  input wire logic win_rsp_last,win_rsp_error
);
  import vector_engine_control_pkg::*;
  logic observing, captured, sending, window_ready, finish_ready, out_valid, out_error, fault, busy;
  logic [p_tile-1:0] captured_mask;
  logic [p_tap_width-1:0] captured_taps;
  logic signed [31:0] captured_accum [p_tile];
  logic signed [15:0] captured_min,captured_max;
  logic captured_average;
  logic [4:0] send_index;
  logic [4:0] out_tag;
  logic signed [15:0] out_data;
  logic [4:0] next_send;
  logic send_has_later;
  int unsigned accepted_windows, completed_channels, skipped_windows;
  wire pool=average_pool || max_pool;
  wire begin_window=pool && !global_pool && state==32'(OUTPUT_INIT) && window_ready;
  wire send_valid=sending && send_index<p_tile && captured_mask[send_index];
  wire finish_last=send_valid && !send_has_later;
  always_comb begin
    next_send='0;send_has_later=0;
    for(int lane=0;lane<p_tile;lane++) begin
      if(captured_mask[lane] && lane>int'(send_index) && !send_has_later) begin
        next_send=5'(lane);send_has_later=1;
      end
    end
  end
  s16_spatial_pool_adapter #(.p_channels(p_tile),.p_window_lanes(p_window_lanes),
      .p_count_width(p_tap_width),.p_tag_width(5),.p_dividers(4)) u_adapter (
    .clk(clk),.rst_n(rst_n),.i_enable(1'b1),
    .i_flush(state_failed || (observing && !captured && state==32'(QUANT_INIT) && valid_taps==0)),
    .i_window_valid(begin_window),.o_window_ready(window_ready),.i_active(active_mask),
    .i_window_seal(observing && state==32'(QUANT_INIT)),
    .i_request_fire((observing || begin_window) && win_req_fire),.i_request_slot(win_req_tag),
    .i_response_fire((observing || begin_window) && win_rsp_fire),.i_response_slot(win_rsp_tag),
    .i_response_column(win_rsp_col),.i_response_mask(win_rsp_mask),.i_response_last(win_rsp_last),
    .i_response_error(win_rsp_error),.i_finish_valid(send_valid),.o_finish_ready(finish_ready),
    .i_finish_last(finish_last),.i_average(captured_average),.i_value(captured_accum[send_index]),
    .i_valid_taps(captured_taps),.i_activation_min(captured_min),.i_activation_max(captured_max),
    .i_tag(send_index),.o_valid(out_valid),.i_ready(1'b1),.o_data(out_data),.o_tag(out_tag),
    .o_error(out_error),.o_fault(fault),.o_busy(busy));

  function automatic shortint signed expected_value(input int signed value,input int count,
      input bit is_average,input shortint signed lower,input shortint signed upper);
    longint signed q,r,magnitude,result;
    begin
      result=value;
      if(is_average) begin
        q=longint'(value)/count; r=longint'(value)%count;
        magnitude=r<0 ? -r : r; result=q;
        if(magnitude>count-magnitude || (magnitude==count-magnitude && (q&1)!=0))
          result=q+(value<0 ? -1 : 1);
      end
      if(result<lower) result=lower;
      if(result>upper) result=upper;
      expected_value=16'(result);
    end
  endfunction

  always @(posedge clk) begin
    if(!rst_n) begin
      observing<=0;captured<=0;sending<=0;send_index<=0;
      captured_mask<=0;captured_taps<=0;captured_min<=0;captured_max<=0;captured_average<=0;
      accepted_windows<=0;completed_channels<=0;skipped_windows<=0;
      for(int lane=0;lane<p_tile;lane++) captured_accum[lane]<=0;
    end else if(state_failed) begin
      observing<=0;captured<=0;sending<=0;
    end else begin
      if(pool && !global_pool && state==32'(OUTPUT_INIT)) begin
        if(window_ready) begin observing<=1;captured<=0;accepted_windows<=accepted_windows+1; end
        else skipped_windows<=skipped_windows+1;
      end
      if(observing && !captured && state==32'(QUANT_INIT)) begin
        if(valid_taps==0) begin observing<=0; end
        else begin
          captured<=1;captured_taps<=valid_taps;captured_mask<=active_mask;
          captured_min<=16'(activation_min);captured_max<=16'(activation_max);captured_average<=average_pool;
          send_index<=0;sending<=1;
          for(int lane=0;lane<p_tile;lane++) captured_accum[lane]<=accum[lane];
        end
      end
      if(sending && !captured_mask[send_index]) begin
        if(send_has_later) send_index<=next_send;
        else begin sending<=0;observing<=0; end
      end else if(send_valid && finish_ready) begin
        if(finish_last) begin sending<=0;observing<=0; end
        else send_index<=next_send;
      end
      if(out_valid) begin
        if(out_error || out_tag>=p_tile || !captured_mask[out_tag] ||
           out_data !== expected_value(captured_accum[out_tag],int'(captured_taps),captured_average,captured_min,captured_max))
          $fatal(1,"空间池化完成器与真实累加状态不一致");
        completed_channels<=completed_channels+1;
      end
    end
  end
  final $display("SPATIAL_ADAPTER windows=%0d channels=%0d skipped=%0d",accepted_windows,completed_channels,skipped_windows);
endmodule

bind vector_engine vector_spatial_adapter_observer #(
  .p_tile(TILE),.p_window_lanes(WINDOW_LANES),.p_tap_width(TAP_COUNT_W)
) u_spatial_adapter_observer (
  .clk(clk),.rst_n(rst_n),.state(32'(state)),.average_pool(avg_pool),.max_pool(max_pool),
  .global_pool(global_pool),.state_failed(state_failed),.active_mask(active_lane_mask),.valid_taps(valid_taps),
  .accum(acc_buf),.activation_min(c.activation_min),.activation_max(c.activation_max),
  .win_req_fire(win_req_valid && win_req_ready),.win_req_tag(win_req_tag),
  .win_rsp_fire(win_rsp_valid && win_rsp_ready),.win_rsp_tag(win_rsp_tag),.win_rsp_col(win_rsp_col),
  .win_rsp_mask(win_rsp_mask),.win_rsp_last(win_rsp_last),.win_rsp_error(win_rsp_error)
);
`endif
