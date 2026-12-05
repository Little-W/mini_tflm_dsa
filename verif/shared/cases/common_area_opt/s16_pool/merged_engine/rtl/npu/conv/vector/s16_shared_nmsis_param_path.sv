`timescale 1ns/1ps
`default_nettype none
// 共用一个量化流水，依序读取双行快照并输出带槽位和通道标识的结果。
module s16_shared_nmsis_param_path #(
  parameter int p_addr_width=12
) (
  input wire logic clk, // 工作时钟。
  input wire logic rst_n, // 低有效复位，取消全部事务。
  input wire logic i_enable, // 当前向量任务持有共享存储访问权。
  input wire logic i_flush, // 取消当前及流水中的全部结果。
  input wire logic i_storage_error, // 共享存储报告访问错误。
  input wire logic i_snapshot_valid, // 十六通道完整累加快照有效。
  output logic o_snapshot_ready, // 可以接收当前快照。
  input wire logic i_snapshot_slot, // 当前快照对应的结果槽编号。
  input wire logic [4:0] i_snapshot_count, // 当前快照的有效通道数量。
  input wire logic [1023:0] i_snapshot_data, // 十六个六十四位累加值。
  output logic [3:0] o_param_index, // 当前量化输入对应的通道编号。
  input wire logic signed [31:0] i_param_multiplier, // 当前通道的三十二位量化乘数。
  input wire logic signed [6:0] i_param_shift, // 当前通道的七位有符号量化位移。
  input wire logic signed [15:0] i_activation_min, // 当前任务的输出下限。
  input wire logic signed [15:0] i_activation_max, // 当前任务的输出上限。
  output logic o_ps_write_en, // 发起共享部分和存储写入。
  output logic [p_addr_width-1:0] o_ps_write_addr, // 当前写入的存储行号。
  output logic [511:0] o_ps_write_data, // 当前写入的完整存储行。
  output logic o_ps_read_en, // 发起共享部分和存储读取。
  output logic [p_addr_width-1:0] o_ps_read_addr, // 当前读取的存储行号。
  input wire logic i_ps_read_valid, // 同步读出的存储行有效。
  input wire logic [511:0] i_ps_read_data, // 同步读取的完整存储行。
  output logic o_result_valid, // 量化结果与标签有效。
  input wire logic i_result_ready, // 下游已准备接收当前结果。
  output logic [4:0] o_result_tag, // 输出结果的槽位和通道编号。
  output logic signed [15:0] o_result, // 当前通道的十六位量化结果。
  output logic o_busy, // 快照仍在处理或量化结果尚未输出。
  output logic o_fault, // 存储访问或量化输入范围错误。
  output logic o_range_fault, // 量化输入超出 NMSIS 定义的范围。
  output logic o_storage_fault // 共享存储访问错误。
);
  logic snapshot_busy, snapshot_ready_internal, snapshot_allowed, stream_valid, pipe_valid, pipe_enable, cancel;
  logic slot_saved;
  logic [1:0] slot_reserved;
  logic [4:0] slot_count[2];
  logic [3:0] channel;
  logic signed [63:0] acc;
  logic [5:0] valid_history;
  logic snapshot_fault, quant_fault, pipe_error;

  assign o_fault = snapshot_fault || quant_fault;
  assign o_range_fault = quant_fault;
  assign o_storage_fault = snapshot_fault || i_storage_error;
  assign cancel = i_flush || i_storage_error || o_fault || (pipe_valid && pipe_error);
  assign snapshot_allowed = !slot_reserved[i_snapshot_slot] && !cancel;
  assign o_snapshot_ready = snapshot_ready_internal && snapshot_allowed;
  assign pipe_enable = !pipe_valid || i_result_ready;
  assign o_param_index = channel;
  assign o_result_valid = pipe_valid && !cancel;
  assign o_busy = snapshot_busy || (|valid_history) || (|slot_reserved);
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin slot_saved <= 0; valid_history <= 0; slot_reserved <= 0; end
    else if (cancel) begin valid_history <= 0; slot_reserved <= 0; end
    else begin
      if (i_snapshot_valid && o_snapshot_ready) begin
        slot_saved <= i_snapshot_slot;
        slot_reserved[i_snapshot_slot] <= 1'b1;
        slot_count[i_snapshot_slot] <= i_snapshot_count;
      end
      if (o_result_valid && i_result_ready && {1'b0,o_result_tag[3:0]}+5'd1==slot_count[o_result_tag[4]])
        slot_reserved[o_result_tag[4]] <= 1'b0;
      if (pipe_enable) valid_history <= {valid_history[4:0],stream_valid};
    end
  end
  // 输入超出 NMSIS 定义范围时取消当前工作并保持错误，等待显式清除。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) quant_fault <= 1'b0;
    else if (i_flush) quant_fault <= 1'b0;
    else if (pipe_valid && pipe_error) quant_fault <= 1'b1;
  end
  s16_snapshot_store #(.p_addr_width(p_addr_width)) u_snapshot (
    .clk(clk),.rst_n(rst_n),.i_enable(i_enable),.i_flush(i_flush || quant_fault || (pipe_valid && pipe_error)),.i_storage_error(i_storage_error),
    .i_snapshot_valid(i_snapshot_valid && snapshot_allowed),.o_snapshot_ready(snapshot_ready_internal),
    .i_snapshot_count(i_snapshot_count),.i_snapshot_data(i_snapshot_data),
    .o_ps_write_en(o_ps_write_en),.o_ps_write_addr(o_ps_write_addr),.o_ps_write_data(o_ps_write_data),
    .o_ps_read_en(o_ps_read_en),.o_ps_read_addr(o_ps_read_addr),.i_ps_read_valid(i_ps_read_valid),.i_ps_read_data(i_ps_read_data),
    .o_quant_valid(stream_valid),.i_quant_ready(pipe_enable),.o_quant_channel(channel),.o_quant_acc(acc),
    .o_busy(snapshot_busy),.o_fault(snapshot_fault));
  s16_nmsis_requant_pipe_six u_quant (
    .clk(clk),.rst_n(rst_n),.i_flush(cancel),.i_en(pipe_enable),.i_valid(stream_valid),
    .i_tag({slot_saved,channel}),.i_acc(acc),.i_multiplier(i_param_multiplier),.i_shift(i_param_shift),
    .i_activation_min(i_activation_min),.i_activation_max(i_activation_max),
    .o_valid(pipe_valid),.o_tag(o_result_tag),.o_error(pipe_error),.o_result(o_result));
endmodule
`default_nettype wire
