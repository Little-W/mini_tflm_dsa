// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 通过向量 DMA 原始读数据通道装载一组有符号64位偏置。
module s16_bias_dma_bridge #(
  parameter int p_bus_width=64,
  parameter int p_channels=16,
  localparam int p_count_width=$clog2(p_channels+1),
  localparam int p_bytes=p_bus_width/8
) (
  input wire logic clk, // 工作时钟。
  input wire logic rst_n, // 低有效复位。
  input wire logic i_flush, // 撤销当前偏置装载。
  input wire logic i_dma_abort, // 共享 DMA 正在执行全局中止。
  input wire logic i_start, // 在空闲时启动一组偏置装载。
  output logic o_start_ready, // 可以接收新的偏置装载。
  input wire logic i_bias_present, // 输入为零时使用零偏置。
  input wire logic [31:0] i_base, // 当前组偏置首字节地址。
  input wire logic [p_count_width-1:0] i_active, // 当前组有效通道数。
  output logic o_dw_req, // 请求共享读取通道。
  input wire logic i_dw_granted, // 共享读取通道允许提交命令。
  output logic o_dw_start, // 提交当前读取命令。
  output logic [31:0] o_dw_base, // 本组偏置首字节地址。
  output logic [31:0] o_dw_rows, // 本次读取的行数。
  output logic [7:0] o_dw_burst_len_m1, // 单行逻辑总线拍数减一。
  input wire logic i_dw_busy, // 共享读取通道仍有该客户的命令。
  input wire logic i_dw_done, // 本次读取命令已结束。
  input wire logic i_dw_error, // 本次读取命令返回错误。
  input wire logic i_dw_raw_valid, // 一拍重组后的原始数据有效。
  input wire logic [p_bus_width-1:0] i_dw_raw_data, // 当前连续数据拍。
  input wire logic i_dma_idle, // 共享 DMA 的已接收事务均已排空。
  output logic o_done, // 当前加载完成、失败或取消的单周期通知。
  output logic o_error, // 已完成的加载发生错误。
  output logic o_cancelled, // 已完成的加载被撤销。
  output logic signed [63:0] o_bias[p_channels] // 按通道输出的完整偏置。
);
  typedef enum logic [2:0] {IDLE, REQUEST, RECEIVE, CHECK, DRAIN} state_t;
  state_t state;
  logic [31:0] base_saved,expected_bytes,received_bytes;
  logic loader_start,loader_flush,loader_valid,loader_ready,loader_fault;
  logic [32:0] input_end;
  logic error_saved,cancel_saved;
  logic [31:0] bytes_after_beat;

  assign input_end={1'b0,i_base}+(33'(i_active)<<3);
  assign bytes_after_beat=received_bytes+(i_dw_raw_valid ? 32'(p_bytes) : 32'd0);
  assign o_start_ready=(state==IDLE) && !i_flush && !i_dma_abort;
  assign loader_start=i_start && o_start_ready;
  assign loader_flush=(i_flush || i_dma_abort) && state!=IDLE;
  assign loader_valid=(state==RECEIVE) && i_dw_raw_valid && !i_flush && !i_dma_abort;
  assign o_dw_req=(state==REQUEST) && !i_flush && !i_dma_abort;
  assign o_dw_start=o_dw_req && i_dw_granted;
  assign o_dw_base=base_saved;
  assign o_dw_rows=32'd1;
  assign o_dw_burst_len_m1=8'((expected_bytes/p_bytes)-1);

  s16_bias_loader #(.p_channels(p_channels),.p_bus_width(p_bus_width)) u_bias_loader (
    .clk(clk),.rst_n(rst_n),.i_flush(loader_flush),.i_start(loader_start),
    .i_bias_present(i_bias_present),.i_active(i_active),.i_valid(loader_valid),
    .i_byte_offset(received_bytes),.i_data(i_dw_raw_data),
    .i_error(i_dw_done && i_dw_error && state==RECEIVE),
    .o_ready(loader_ready),.o_fault(loader_fault),.o_bias(o_bias)
  );

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state<=IDLE;base_saved<=0;expected_bytes<=0;received_bytes<=0;
      error_saved<=0;cancel_saved<=0;o_done<=0;o_error<=0;o_cancelled<=0;
    end else begin
      o_done<=0;
      case (state)
        IDLE: if (loader_start) begin
          base_saved<=i_base;expected_bytes<=32'(i_active)<<3;received_bytes<=0;
          error_saved<=0;cancel_saved<=0;o_error<=0;o_cancelled<=0;
          if (i_active==0 || i_active>p_count_width'(p_channels) ||
              (input_end[32] && (|input_end[31:0]))) begin
            error_saved<=1;state<=DRAIN;
          end else if (!i_bias_present) state<=CHECK;
          else state<=REQUEST;
        end
        REQUEST: begin
          if (i_flush || i_dma_abort) begin cancel_saved<=1;state<=DRAIN; end
          else if (o_dw_start) state<=RECEIVE;
        end
        RECEIVE: begin
          if (i_flush || i_dma_abort) begin cancel_saved<=1;state<=DRAIN; end
          else begin
            if (i_dw_raw_valid) received_bytes<=bytes_after_beat;
            if (i_dw_done) begin
              if (i_dw_error || bytes_after_beat!=expected_bytes) begin error_saved<=1;state<=DRAIN; end
              else state<=CHECK;
            end
          end
        end
        CHECK: begin
          if (i_flush || i_dma_abort) begin cancel_saved<=1;state<=DRAIN; end
          else if (loader_fault) begin error_saved<=1;state<=DRAIN; end
          else if (loader_ready) begin o_done<=1;o_error<=0;o_cancelled<=0;state<=IDLE; end
        end
        DRAIN: if (!i_dw_busy && i_dma_idle) begin
          o_done<=1;o_error<=error_saved;o_cancelled<=cancel_saved;state<=IDLE;
        end
        default: state<=IDLE;
      endcase
    end
  end
endmodule
`default_nettype wire
