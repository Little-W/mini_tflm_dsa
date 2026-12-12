// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none
// 使用共享部分和存储、公共量化流水和DMA写回处理空间结果。
module s16_dw_backend #(parameter int p_bus_width=64, p_addr_width=12, p_channels=16) (
  input wire logic clk, rst_n, i_enable, i_flush, i_dma_abort, i_storage_error,
  input wire logic i_pool_mode, i_pool_start,
  output logic o_pool_start_ready,
  input wire logic [31:0] i_pool_address,
  input wire logic [4:0] i_pool_count,
  input wire logic i_pool_data_valid,
  output logic o_pool_data_ready,
  input wire logic [4:0] i_pool_channel,
  input wire logic signed [15:0] i_pool_data,
  input wire logic i_pool_cancel,
  output logic o_pool_write_done, o_pool_write_error, o_pool_write_busy,
  input wire logic i_snapshot_valid,
  output logic o_snapshot_ready,
  input wire logic [1023:0] i_snapshot_data,
  input wire logic [4:0] i_snapshot_count,
  input wire logic [31:0] i_snapshot_address,
  output logic [4:0] o_param_index,
  input wire logic signed [31:0] i_param_multiplier,
  input wire logic signed [6:0] i_param_shift,
  input wire logic signed [15:0] i_activation_min, i_activation_max,
  output logic o_ps_write_en,
  output logic [p_addr_width-1:0] o_ps_write_addr,
  output logic [511:0] o_ps_write_data,
  output logic o_ps_read_en,
  output logic [p_addr_width-1:0] o_ps_read_addr,
  input wire logic i_ps_read_valid, i_ps_drain_ready,
  input wire logic [511:0] i_ps_read_data,
  output logic o_quant_req_valid,
  input wire logic i_quant_req_ready,
  output logic [4:0] o_quant_req_tag,
  output logic signed [63:0] o_quant_req_acc,
  output logic signed [31:0] o_quant_req_multiplier,
  output logic signed [6:0] o_quant_req_shift,
  output logic signed [15:0] o_quant_req_min, o_quant_req_max,
  input wire logic i_quant_rsp_valid,
  output logic o_quant_rsp_ready,
  input wire logic [4:0] i_quant_rsp_tag,
  input wire logic signed [15:0] i_quant_rsp_data,
  input wire logic i_quant_rsp_error,
  output logic o_quant_flush,
  input wire logic i_quant_idle,
  output logic o_dw_wr_req,
  input wire logic i_dw_wr_granted,
  output logic o_dw_wr_start,
  output logic [31:0] o_dw_wr_base, o_dw_wr_rows,
  output logic [7:0] o_dw_wr_burst_len_m1,
  output logic [p_bus_width-1:0] o_dw_src_wdata,
  output logic [p_bus_width/8-1:0] o_dw_src_wmask,
  output logic o_dw_src_wvalid,
  input wire logic i_dw_src_wready, i_dw_wr_busy, i_dw_wr_done, i_dw_wr_error, i_dma_idle,
  output logic o_snapshot_retired, o_busy, o_range_error, o_bus_error
);
  logic snapshot_ready_internal,slot,quant_valid,quant_ready,quant_busy,quant_fault;
  logic quant_range_fault,quant_storage_fault,bridge_ready,bridge_done,bridge_error,bridge_cancelled;
  logic [3:0] param_index;
  logic [4:0] quant_tag;
  logic signed [15:0] quant_result;
  logic inflight,pool_inflight,bridge_owner_pool,range_saved,bus_saved,bridge_data_ready;
  logic pool_start_fire,dw_start_fire;
  logic snapshot_ready_next, snapshot_ready_q;
  assign snapshot_ready_next = snapshot_ready_internal && bridge_ready && !inflight && !pool_inflight && !i_pool_mode &&
      !i_flush && !i_dma_abort && !o_range_error && !o_bus_error;
  // 寄存输出快照就绪信号，隔离 s16_dw_backend 到 vector_engine / shared_storage 的长组合链。
  assign o_snapshot_ready = snapshot_ready_q && !i_flush && !i_dma_abort;
  assign o_pool_start_ready=i_pool_mode && bridge_ready && !inflight && !pool_inflight && !i_flush &&
      !i_dma_abort && !i_pool_cancel && !o_range_error && !o_bus_error;
  assign pool_start_fire=i_pool_start && o_pool_start_ready;
  assign dw_start_fire=i_snapshot_valid && o_snapshot_ready;
  assign quant_ready=!bridge_owner_pool && bridge_data_ready;
  assign o_pool_data_ready=bridge_owner_pool && pool_inflight && bridge_data_ready;
  assign o_pool_write_done=bridge_done && bridge_owner_pool;
  assign o_pool_write_error=bridge_owner_pool && (bridge_error || bridge_cancelled);
  assign o_pool_write_busy=pool_inflight;
  assign o_param_index={1'b0,param_index};
  assign o_busy=inflight || pool_inflight || quant_busy;
  assign o_range_error=range_saved || quant_range_fault;
  assign o_bus_error=bus_saved || quant_storage_fault || (bridge_done && bridge_error);
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      slot<=0;inflight<=0;pool_inflight<=0;bridge_owner_pool<=0;range_saved<=0;bus_saved<=0;snapshot_ready_q<=0;
    end else if (i_flush) begin
      if (bridge_done) begin inflight<=0;pool_inflight<=0;end
      range_saved<=0;bus_saved<=0;snapshot_ready_q<=0;
    end else begin
      if (dw_start_fire) begin slot<=!slot;inflight<=1;bridge_owner_pool<=0;end
      if (pool_start_fire) begin pool_inflight<=1;bridge_owner_pool<=1;end
      if (quant_range_fault) range_saved<=1;
      if (quant_storage_fault || (bridge_done && bridge_error)) bus_saved<=1;
      if (bridge_done) begin inflight<=0;pool_inflight<=0;end
      snapshot_ready_q <= (dw_start_fire || pool_start_fire) ? 1'b0 : snapshot_ready_next;
    end
  end
  assign o_snapshot_retired=bridge_done && !bridge_owner_pool && !bridge_error && !bridge_cancelled && !o_range_error && !o_bus_error;
  s16_shared_nmsis_param_path #(.p_addr_width(p_addr_width)) u_quant (
    .clk(clk),.rst_n(rst_n),.i_enable(i_enable),.i_flush(i_flush || (bridge_done && (bridge_error || bridge_cancelled))),
    .i_storage_error(i_storage_error),.i_snapshot_valid(i_snapshot_valid && o_snapshot_ready),
    .o_snapshot_ready(snapshot_ready_internal),.i_snapshot_slot(slot),.i_snapshot_count(i_snapshot_count),.i_snapshot_data(i_snapshot_data),
    .o_param_index(param_index),.i_param_multiplier(i_param_multiplier),.i_param_shift(i_param_shift),
    .i_activation_min(i_activation_min),.i_activation_max(i_activation_max),
    .o_ps_write_en(o_ps_write_en),.o_ps_write_addr(o_ps_write_addr),.o_ps_write_data(o_ps_write_data),
    .o_ps_read_en(o_ps_read_en),.o_ps_read_addr(o_ps_read_addr),.i_ps_read_valid(i_ps_read_valid),.i_ps_read_data(i_ps_read_data),
    .i_ps_drain_ready(i_ps_drain_ready),.o_quant_req_valid(o_quant_req_valid),.i_quant_req_ready(i_quant_req_ready),
    .o_quant_req_tag(o_quant_req_tag),.o_quant_req_acc(o_quant_req_acc),.o_quant_req_multiplier(o_quant_req_multiplier),
    .o_quant_req_shift(o_quant_req_shift),.o_quant_req_min(o_quant_req_min),.o_quant_req_max(o_quant_req_max),
    .i_quant_rsp_valid(i_quant_rsp_valid),.o_quant_rsp_ready(o_quant_rsp_ready),.i_quant_rsp_tag(i_quant_rsp_tag),
    .i_quant_rsp_data(i_quant_rsp_data),.i_quant_rsp_error(i_quant_rsp_error),.o_quant_flush(o_quant_flush),.i_quant_idle(i_quant_idle),
    .o_result_valid(quant_valid),.i_result_ready(quant_ready),.o_result_tag(quant_tag),.o_result(quant_result),
    .o_busy(quant_busy),.o_fault(quant_fault),.o_range_fault(quant_range_fault),.o_storage_fault(quant_storage_fault));
  s16_output_dma_bridge #(.p_bus_width(p_bus_width), .p_channels(p_channels)) u_write (
    .clk(clk),.rst_n(rst_n),.i_flush(i_flush || i_storage_error || (bridge_owner_pool ? i_pool_cancel : quant_fault)),.i_dma_abort(i_dma_abort),
    .i_start(dw_start_fire || pool_start_fire),.o_start_ready(bridge_ready),
    .i_base(i_pool_mode ? i_pool_address : i_snapshot_address),.i_count(i_pool_mode ? i_pool_count : i_snapshot_count),
    .i_data_valid(bridge_owner_pool ? i_pool_data_valid : quant_valid),.o_data_ready(bridge_data_ready),
    .i_channel(bridge_owner_pool ? i_pool_channel : {1'b0,quant_tag[3:0]}),.i_data(bridge_owner_pool ? i_pool_data : quant_result),
    .o_dw_wr_req(o_dw_wr_req),.i_dw_wr_granted(i_dw_wr_granted),.o_dw_wr_start(o_dw_wr_start),.o_dw_wr_base(o_dw_wr_base),
    .o_dw_wr_rows(o_dw_wr_rows),.o_dw_wr_burst_len_m1(o_dw_wr_burst_len_m1),.o_dw_src_wdata(o_dw_src_wdata),
    .o_dw_src_wmask(o_dw_src_wmask),.o_dw_src_wvalid(o_dw_src_wvalid),.i_dw_src_wready(i_dw_src_wready),
    .i_dw_wr_busy(i_dw_wr_busy),.i_dw_wr_done(i_dw_wr_done),.i_dw_wr_error(i_dw_wr_error),.i_dma_idle(i_dma_idle),
    .o_done(bridge_done),.o_error(bridge_error),.o_cancelled(bridge_cancelled));
endmodule
`default_nettype wire
