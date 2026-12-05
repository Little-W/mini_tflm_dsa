`timescale 1ns/1ps
`default_nettype none
// 接收深度卷积快照，使用共享部分和存储、NMSIS量化和DMA写回完成一个像素。
module s16_dw_backend #(
  parameter int p_bus_width=64,
  parameter int p_addr_width=12
) (
  input wire logic clk, // 工作时钟。
  input wire logic rst_n, // 低有效复位。
  input wire logic i_enable, // 当前任务持有共享部分和存储权限。
  input wire logic i_flush, // 取消当前后级任务。
  input wire logic i_dma_abort, // DMA正在执行全局中止。
  input wire logic i_storage_error, // 共享存储发生访问错误。
  input wire logic i_snapshot_valid, // 累加快照及元数据有效。
  output logic o_snapshot_ready, // 可以接收当前快照。
  input wire logic [1023:0] i_snapshot_data, // 十六通道的六十四位累加值。
  input wire logic [4:0] i_snapshot_count, // 当前像素有效通道数。
  input wire logic [31:0] i_snapshot_address, // 当前像素输出的首字节地址。
  output logic [4:0] o_param_index, // 当前量化通道的参数读取编号。
  input wire logic signed [31:0] i_param_multiplier, // 当前通道量化乘数。
  input wire logic signed [6:0] i_param_shift, // 当前通道量化位移。
  input wire logic signed [15:0] i_activation_min, // 输出激活下限。
  input wire logic signed [15:0] i_activation_max, // 输出激活上限。
  output logic o_ps_write_en, // 发起共享部分和存储写入。
  output logic [p_addr_width-1:0] o_ps_write_addr, // 写入的部分和行号。
  output logic [511:0] o_ps_write_data, // 当前写入的部分和行。
  output logic o_ps_read_en, // 发起共享部分和存储读取。
  output logic [p_addr_width-1:0] o_ps_read_addr, // 读取的部分和行号。
  input wire logic i_ps_read_valid, // 共享部分和读取返回有效。
  input wire logic [511:0] i_ps_read_data, // 共享部分和返回的数据行。
  output logic o_dw_wr_req, // 请求共享DMA写入通道。
  input wire logic i_dw_wr_granted, // 共享DMA写入通道已授予。
  output logic o_dw_wr_start, // 提交写入命令。
  output logic [31:0] o_dw_wr_base, // 对齐的首个写入地址。
  output logic [31:0] o_dw_wr_rows, // 当前写入命令的行数。
  output logic [7:0] o_dw_wr_burst_len_m1, // 当前命令的总线拍数减一。
  output logic [p_bus_width-1:0] o_dw_src_wdata, // DMA写入数据。
  output logic [p_bus_width/8-1:0] o_dw_src_wmask, // DMA写入逐字节有效标志。
  output logic o_dw_src_wvalid, // DMA写入数据有效。
  input wire logic i_dw_src_wready, // DMA能够接收当前写入数据。
  input wire logic i_dw_wr_busy, // DMA写入客户当前有未完成事务。
  input wire logic i_dw_wr_done, // DMA写入命令已结束。
  input wire logic i_dw_wr_error, // DMA写入命令发生错误。
  input wire logic i_dma_idle, // 共享DMA全部请求和响应已经排空。
  output logic o_snapshot_retired, // 当前快照的写入已经完成且无错误。
  output logic o_busy, // 量化或DMA写回仍在处理当前像素。
  output logic o_range_error, // 累加值或量化位移超出支持范围。
  output logic o_bus_error // 存储或DMA写回发生错误。
);
  logic snapshot_ready_internal,slot,quant_valid,quant_ready,quant_busy,quant_fault;
  logic quant_range_fault,quant_storage_fault,bridge_ready,bridge_done,bridge_error,bridge_cancelled;
  logic [3:0] param_index;
  logic [4:0] quant_tag;
  logic signed [15:0] quant_result;
  logic inflight,range_saved,bus_saved;
  assign o_snapshot_ready=snapshot_ready_internal && bridge_ready && !inflight && !i_flush && !i_dma_abort && !o_range_error && !o_bus_error;
  assign o_param_index={1'b0,param_index};
  assign o_busy=inflight || quant_busy || !bridge_ready;
  assign o_range_error=range_saved || quant_range_fault;
  assign o_bus_error=bus_saved || quant_storage_fault;
  // 错误保持到上层取消或复位，成功完成需等待写回桥确认DMA排空。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin slot<=0;inflight<=0;range_saved<=0;bus_saved<=0;end
    else if (i_flush) begin inflight<=0;range_saved<=0;bus_saved<=0;end
    else begin
      if (i_snapshot_valid && o_snapshot_ready) begin slot<=!slot;inflight<=1;end
      if (quant_range_fault) range_saved<=1;
      if (quant_storage_fault || (bridge_done && bridge_error)) bus_saved<=1;
      if (bridge_done) inflight<=0;
    end
  end
  assign o_snapshot_retired=bridge_done && !bridge_error && !bridge_cancelled && !o_range_error && !o_bus_error;
  s16_shared_nmsis_param_path #(.p_addr_width(p_addr_width)) u_quant (
    .clk(clk),.rst_n(rst_n),.i_enable(i_enable),.i_flush(i_flush || (bridge_done && (bridge_error || bridge_cancelled))),
    .i_storage_error(i_storage_error),.i_snapshot_valid(i_snapshot_valid && o_snapshot_ready),
    .o_snapshot_ready(snapshot_ready_internal),.i_snapshot_slot(slot),.i_snapshot_count(i_snapshot_count),.i_snapshot_data(i_snapshot_data),
    .o_param_index(param_index),.i_param_multiplier(i_param_multiplier),.i_param_shift(i_param_shift),
    .i_activation_min(i_activation_min),.i_activation_max(i_activation_max),
    .o_ps_write_en(o_ps_write_en),.o_ps_write_addr(o_ps_write_addr),.o_ps_write_data(o_ps_write_data),
    .o_ps_read_en(o_ps_read_en),.o_ps_read_addr(o_ps_read_addr),.i_ps_read_valid(i_ps_read_valid),.i_ps_read_data(i_ps_read_data),
    .o_result_valid(quant_valid),.i_result_ready(quant_ready),.o_result_tag(quant_tag),.o_result(quant_result),
    .o_busy(quant_busy),.o_fault(quant_fault),.o_range_fault(quant_range_fault),.o_storage_fault(quant_storage_fault));
  s16_output_dma_bridge #(.p_bus_width(p_bus_width)) u_write (
    .clk(clk),.rst_n(rst_n),.i_flush(i_flush || quant_fault || i_storage_error),.i_dma_abort(i_dma_abort),
    .i_start(i_snapshot_valid && o_snapshot_ready),.o_start_ready(bridge_ready),.i_base(i_snapshot_address),.i_count(i_snapshot_count),
    .i_data_valid(quant_valid),.o_data_ready(quant_ready),.i_channel({1'b0,quant_tag[3:0]}),.i_data(quant_result),
    .o_dw_wr_req(o_dw_wr_req),.i_dw_wr_granted(i_dw_wr_granted),.o_dw_wr_start(o_dw_wr_start),.o_dw_wr_base(o_dw_wr_base),
    .o_dw_wr_rows(o_dw_wr_rows),.o_dw_wr_burst_len_m1(o_dw_wr_burst_len_m1),.o_dw_src_wdata(o_dw_src_wdata),
    .o_dw_src_wmask(o_dw_src_wmask),.o_dw_src_wvalid(o_dw_src_wvalid),.i_dw_src_wready(i_dw_src_wready),
    .i_dw_wr_busy(i_dw_wr_busy),.i_dw_wr_done(i_dw_wr_done),.i_dw_wr_error(i_dw_wr_error),.i_dma_idle(i_dma_idle),
    .o_done(bridge_done),.o_error(bridge_error),.o_cancelled(bridge_cancelled));
endmodule
`default_nettype wire
