// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none
// 依序读取双行快照，向共享量化流水提交带槽位和通道标识的请求。
module s16_shared_nmsis_param_path #(parameter int p_addr_width=12) (
  input wire logic clk, rst_n, i_enable, i_flush, i_storage_error, i_snapshot_valid,
  output logic o_snapshot_ready,
  input wire logic i_snapshot_slot,
  input wire logic [4:0] i_snapshot_count,
  input wire logic [1023:0] i_snapshot_data,
  output logic [3:0] o_param_index,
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
  output logic o_result_valid,
  input wire logic i_result_ready,
  output logic [4:0] o_result_tag,
  output logic signed [15:0] o_result,
  output logic o_busy, o_fault, o_range_fault, o_storage_fault
);
  logic snapshot_busy, snapshot_ready_internal, snapshot_allowed, stream_valid, cancel;
  logic slot_saved;
  logic [1:0] slot_reserved;
  logic [4:0] slot_count[2];
  logic [3:0] channel;
  logic signed [63:0] acc;
  logic snapshot_fault, quant_fault;
  assign o_fault = snapshot_fault || o_range_fault;
  assign o_range_fault = !i_flush && (quant_fault || (i_quant_rsp_valid && i_quant_rsp_error));
  assign o_storage_fault = snapshot_fault || i_storage_error;
  assign cancel = i_flush || i_storage_error || snapshot_fault || quant_fault;
  assign snapshot_allowed = !slot_reserved[i_snapshot_slot] && !cancel;
  assign o_snapshot_ready = snapshot_ready_internal && snapshot_allowed;
  assign o_param_index = channel;
  assign o_quant_req_valid = stream_valid && !cancel;
  assign o_quant_req_tag = {slot_saved,channel};
  assign o_quant_req_acc = acc;
  assign o_quant_req_multiplier = i_param_multiplier;
  assign o_quant_req_shift = i_param_shift;
  assign o_quant_req_min = i_activation_min;
  assign o_quant_req_max = i_activation_max;
  assign o_quant_rsp_ready = !cancel && (i_result_ready || (i_quant_rsp_valid && i_quant_rsp_error));
  assign o_quant_flush = cancel;
  assign o_result_valid = i_quant_rsp_valid && !i_quant_rsp_error && !cancel;
  assign o_result_tag = i_quant_rsp_tag;
  assign o_result = i_quant_rsp_data;
  assign o_busy = snapshot_busy || !i_quant_idle || (|slot_reserved);
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin slot_saved <= 0; slot_reserved <= 0; end
    else if (cancel) slot_reserved <= 0;
    else begin
      if (i_snapshot_valid && o_snapshot_ready) begin
        slot_saved <= i_snapshot_slot;
        slot_reserved[i_snapshot_slot] <= 1'b1;
        slot_count[i_snapshot_slot] <= i_snapshot_count;
      end
      if (o_result_valid && i_result_ready && {1'b0,o_result_tag[3:0]}+5'd1==slot_count[o_result_tag[4]])
        slot_reserved[o_result_tag[4]] <= 1'b0;
    end
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) quant_fault <= 1'b0;
    else if (i_flush) quant_fault <= 1'b0;
    else if (i_quant_rsp_valid && i_quant_rsp_error) quant_fault <= 1'b1;
  end
  s16_snapshot_store #(.p_addr_width(p_addr_width)) u_snapshot (
    .clk(clk),.rst_n(rst_n),.i_enable(i_enable),.i_flush(i_flush || quant_fault || (i_quant_rsp_valid && i_quant_rsp_error)),
    .i_storage_error(i_storage_error),.i_snapshot_valid(i_snapshot_valid && snapshot_allowed),.o_snapshot_ready(snapshot_ready_internal),
    .i_snapshot_count(i_snapshot_count),.i_snapshot_data(i_snapshot_data),
    .o_ps_write_en(o_ps_write_en),.o_ps_write_addr(o_ps_write_addr),.o_ps_write_data(o_ps_write_data),
    .o_ps_read_en(o_ps_read_en),.o_ps_read_addr(o_ps_read_addr),.i_ps_read_valid(i_ps_read_valid),.i_ps_read_data(i_ps_read_data),
    .i_ps_drain_ready(i_ps_drain_ready),.o_quant_valid(stream_valid),.i_quant_ready(i_quant_req_ready && !cancel),
    .o_quant_channel(channel),.o_quant_acc(acc),.o_busy(snapshot_busy),.o_fault(snapshot_fault));
endmodule
`default_nettype wire
