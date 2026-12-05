`timescale 1ns/1ps
`default_nettype none
// 将十六通道六十四位快照分两行保存，并按通道顺序返回量化输入。
module s16_snapshot_store #(
  parameter int p_addr_width=12
) (
  input wire logic clk, // 工作时钟。
  input wire logic rst_n, // 低有效复位，取消全部在途事务。
  input wire logic i_enable, // 向量任务持有共享存储访问权。
  input wire logic i_flush, // 取消当前快照及待读取结果。
  input wire logic i_storage_error, // 共享存储发生错误。
  input wire logic i_snapshot_valid, // 完整十六通道快照有效。
  output logic o_snapshot_ready, // 当前边沿可接收完整快照。
  input wire logic [4:0] i_snapshot_count, // 当前快照的有效通道数量。
  input wire logic [1023:0] i_snapshot_data, // 十六个有符号六十四位累加值。
  output logic o_ps_write_en, // 写入一行五百一十二位数据。
  output logic [p_addr_width-1:0] o_ps_write_addr, // 部分和写入行号。
  output logic [511:0] o_ps_write_data, // 待写入的八个完整累加值。
  output logic o_ps_read_en, // 读取一行五百一十二位数据。
  output logic [p_addr_width-1:0] o_ps_read_addr, // 部分和读取行号。
  input wire logic i_ps_read_valid, // 共享存储读请求下一周期的数据有效。
  input wire logic [511:0] i_ps_read_data, // 共享存储返回的数据行。
  output logic o_quant_valid, // 当前通道的量化输入有效。
  input wire logic i_quant_ready, // 量化流水可以接收当前通道。
  output logic [3:0] o_quant_channel, // 当前结果对应的通道编号。
  output logic signed [63:0] o_quant_acc, // 当前通道的完整累加值。
  output logic o_busy, // 正在保存、读取或提交快照。
  output logic o_fault // 发生存储错误，等待复位或取消清除。
);
  typedef enum logic [2:0] {IDLE, WRITE_HIGH, READ_LOW, WAIT_LOW, READ_HIGH, WAIT_HIGH, STREAM} state_t;
  state_t state;
  logic [511:0] high_saved, low_read, high_read;
  logic [3:0] channel;
  logic [4:0] channel_count;

  assign o_snapshot_ready = (state==IDLE) && i_enable && !i_flush && !i_storage_error && !o_fault &&
      i_snapshot_count != 0 && i_snapshot_count <= 16;
  assign o_ps_write_en = !i_flush && !i_storage_error && !o_fault && i_enable &&
      (((state==IDLE) && i_snapshot_valid && o_snapshot_ready) || (state==WRITE_HIGH));
  assign o_ps_write_addr = state==WRITE_HIGH ? p_addr_width'(1) : '0;
  assign o_ps_write_data = state==WRITE_HIGH ? high_saved : i_snapshot_data[511:0];
  assign o_ps_read_en = !i_flush && !i_storage_error && !o_fault && i_enable &&
      ((state==READ_LOW) || (state==READ_HIGH));
  assign o_ps_read_addr = state==READ_HIGH ? p_addr_width'(1) : '0;
  assign o_quant_valid = state==STREAM && !i_flush && !i_storage_error && !o_fault;
  assign o_quant_channel = channel;
  assign o_quant_acc = channel[3] ? $signed(high_read[64*channel[2:0]+:64]) :
      $signed(low_read[64*channel[2:0]+:64]);
  assign o_busy = (state!=IDLE);

  // 一个快照独占两行：依次写入、读取并按通道顺序提交；读响应即使暂停也要捕获。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state <= IDLE;
      channel <= '0;
      o_fault <= 1'b0;
    end else if (i_flush) begin
      state <= IDLE;
      channel <= '0;
      o_fault <= 1'b0;
    end else if (i_storage_error) begin
      state <= IDLE;
      channel <= '0;
      o_fault <= 1'b1;
    end else if (!o_fault) begin
      case (state)
        IDLE: if (i_snapshot_valid && o_snapshot_ready) begin
          high_saved <= i_snapshot_data[1023:512];
          channel_count <= i_snapshot_count;
          state <= WRITE_HIGH;
        end
        WRITE_HIGH: if (i_enable) state <= READ_LOW;
        READ_LOW: if (i_enable) state <= WAIT_LOW;
        WAIT_LOW: begin
          if (i_ps_read_valid) begin low_read <= i_ps_read_data; state <= READ_HIGH; end
          else if (!i_enable) state <= READ_LOW;
        end
        READ_HIGH: if (i_enable) state <= WAIT_HIGH;
        WAIT_HIGH: begin
          if (i_ps_read_valid) begin high_read <= i_ps_read_data; channel <= 0; state <= STREAM; end
          else if (!i_enable) state <= READ_HIGH;
        end
        STREAM: if (o_quant_valid && i_quant_ready) begin
          if ({1'b0,channel}+5'd1==channel_count) begin channel <= 0; state <= IDLE; end
          else channel <= channel+1'b1;
        end
        default: state <= IDLE;
      endcase
    end
  end
endmodule
`default_nettype wire
