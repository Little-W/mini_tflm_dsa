// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none

// 将十六位结果打包并通过共享 DMA 写出，取消后排空已经提交的事务。
module s16_output_dma_bridge #(
  parameter int p_bus_width=64,
  parameter int p_channels=16,
  localparam int p_bytes=p_bus_width/8,
  localparam int p_count_width=$clog2(p_channels+1),
  localparam int p_offset_width=$clog2(p_bytes)
) (
  input wire logic clk, // 工作时钟。
  input wire logic rst_n, // 低有效复位。
  input wire logic i_flush, // 取消当前写回。
  input wire logic i_dma_abort, // 共享 DMA 正在执行全局中止。
  input wire logic i_start, // 在空闲时开始写回。
  output logic o_start_ready, // 可以接收新的写回任务。
  input wire logic [31:0] i_base, // 当前结果的首字节地址。
  input wire logic [p_count_width-1:0] i_count, // 有效结果通道数。
  input wire logic i_data_valid, // 当前通道数据有效。
  output logic o_data_ready, // 可以接收当前通道数据。
  input wire logic [p_count_width-1:0] i_channel, // 当前结果的通道编号。
  input wire logic signed [15:0] i_data, // 当前通道的有符号结果。
  output logic o_dw_wr_req, // 请求共享写入通道。
  input wire logic i_dw_wr_granted, // 共享写入通道已授予。
  output logic o_dw_wr_start, // 提交写入命令。
  output logic [31:0] o_dw_wr_base, // 总线字对齐的首个写入地址。
  output logic [31:0] o_dw_wr_rows, // 当前命令的写入行数。
  output logic [7:0] o_dw_wr_burst_len_m1, // 逻辑总线拍数减一。
  output logic [p_bus_width-1:0] o_dw_src_wdata, // 当前总线写数据。
  output logic [p_bytes-1:0] o_dw_src_wmask, // 当前写数据逐字节使能。
  output logic o_dw_src_wvalid, // 当前写数据有效。
  input wire logic i_dw_src_wready, // 共享写入通道可接收数据。
  input wire logic i_dw_wr_busy, // 共享写入通道有该客户的任务。
  input wire logic i_dw_wr_done, // 当前写入命令完成。
  input wire logic i_dw_wr_error, // 当前写入命令返回错误。
  input wire logic i_dma_idle, // 共享 DMA 的已接收事务均已排空。
  output logic o_done, // 当前任务结束的单周期通知。
  output logic o_error, // 已结束的任务发生错误。
  output logic o_cancelled // 已结束的任务被撤销。
);
  typedef enum logic [1:0] {IDLE, REQUEST, TRANSFER, DRAIN} state_t;
  state_t state;
  logic [31:0] base_saved;
  logic [7:0] total_beats, sent_beats;
  logic error_saved,cancel_saved,cancel_pending,packer_flush_pending;
  logic packer_ready,packer_valid,packer_last,unused_packer_done,unused_packer_busy,packer_fault;
  logic [31:0] packer_addr;
  logic [p_bus_width-1:0] packer_data;
  logic [p_bytes-1:0] packer_mask;
  logic cancel_data,packer_flush;
  logic [32:0] input_end;
  logic [p_count_width+p_offset_width+1:0] span_bytes;

  assign input_end={1'b0,i_base}+(33'(i_count)<<1);
  assign span_bytes=(p_count_width+p_offset_width+2)'(i_base[p_offset_width-1:0])+
                    ((p_count_width+p_offset_width+2)'(i_count)<<1);
  assign o_start_ready=(state==IDLE) && !i_flush && !i_dma_abort;
  assign o_dw_wr_req=(state==REQUEST || state==TRANSFER) && !i_dma_abort;
  assign o_dw_wr_start=(state==REQUEST) && i_dw_wr_granted && !i_flush;
  assign o_dw_wr_base=base_saved;
  assign o_dw_wr_rows=32'd1;
  assign o_dw_wr_burst_len_m1=total_beats-8'd1;
  // 撤销时先保持已经呈现的写数据，直到该拍被接收。
  assign cancel_data=cancel_saved || packer_fault || ((i_flush || cancel_pending) && !packer_valid);
  assign packer_flush=packer_flush_pending;
  assign o_data_ready=(state==TRANSFER) && !cancel_data && !cancel_pending && !i_flush && !i_dma_abort && packer_ready;
  assign o_dw_src_wvalid=(state==TRANSFER) && (cancel_data ? sent_beats<total_beats : packer_valid);
  assign o_dw_src_wdata=cancel_data ? '0 : packer_data;
  assign o_dw_src_wmask=cancel_data ? '0 : packer_mask;

  s16_output_packer #(.p_bus_width(p_bus_width),.p_channels(p_channels)) u_packer (
    .clk(clk),.rst_n(rst_n),.i_flush(packer_flush),.i_start(i_start && o_start_ready),
    .i_base(i_base),.i_count(i_count),.i_data_valid(i_data_valid && state==TRANSFER && !cancel_pending && !i_flush && !i_dma_abort),
    .o_data_ready(packer_ready),.i_channel(i_channel),.i_data(i_data),
    .o_write_valid(packer_valid),.i_write_ready(i_dw_src_wready && !cancel_data),
    .o_write_addr(packer_addr),.o_write_data(packer_data),.o_write_mask(packer_mask),
    .o_write_last(packer_last),.o_done(unused_packer_done),.o_busy(unused_packer_busy),.o_fault(packer_fault)
  );

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state<=IDLE;base_saved<=0;total_beats<=0;sent_beats<=0;
      error_saved<=0;cancel_saved<=0;cancel_pending<=0;packer_flush_pending<=0;o_done<=0;o_error<=0;o_cancelled<=0;
    end else begin
      o_done<=0;packer_flush_pending<=0;
      case (state)
        IDLE: if (i_start && o_start_ready) begin
          base_saved<={i_base[31:p_offset_width],{p_offset_width{1'b0}}};
          total_beats<=8'((32'(span_bytes)+p_bytes-1)/p_bytes);sent_beats<=0;
          error_saved<=0;cancel_saved<=0;cancel_pending<=0;o_error<=0;o_cancelled<=0;
          if (i_base[0] || i_count==0 || i_count>p_count_width'(p_channels) ||
              (input_end[32] && (|input_end[31:0]))) begin error_saved<=1;state<=DRAIN; end
          else state<=REQUEST;
        end
        REQUEST: begin
          if (i_flush || i_dma_abort) begin cancel_saved<=1;packer_flush_pending<=1;state<=DRAIN; end
          else if (o_dw_wr_start) state<=TRANSFER;
        end
        TRANSFER: begin
          if (i_dma_abort) begin cancel_saved<=1;cancel_pending<=0;packer_flush_pending<=1; end
          else if (i_flush || cancel_pending) begin
            if (packer_valid && !i_dw_src_wready) cancel_pending<=1;
            else begin cancel_saved<=1;cancel_pending<=0;packer_flush_pending<=1;end
          end
          if (packer_fault) error_saved<=1;
          if (o_dw_src_wvalid && i_dw_src_wready) begin
            sent_beats<=sent_beats+8'd1;
            if (!cancel_data && (packer_addr!=base_saved+(32'(sent_beats)*p_bytes) ||
                packer_last!=(sent_beats+8'd1==total_beats))) begin
              error_saved<=1;cancel_saved<=1;packer_flush_pending<=1;
            end
          end
          if (i_dma_abort) state<=DRAIN;
          else if (i_dw_wr_done) begin
            if (i_dw_wr_error || sent_beats!=total_beats) error_saved<=1;
            state<=DRAIN;
          end
        end
        DRAIN: if (!i_dw_wr_busy && i_dma_idle) begin
          o_done<=1;o_error<=error_saved;o_cancelled<=cancel_saved;state<=IDLE;
        end
        default: state<=IDLE;
      endcase
    end
  end
endmodule
`default_nettype wire
