// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none
// 将十六通道六十四位快照分两行保存，并按通道顺序返回量化输入。
// 写使能、写地址与写数据均由本地寄存器直接驱动，切断 state_failed -> 共享存储 BRAM WEA 的组合关键路径。
module s16_snapshot_store #(parameter int p_addr_width=12) (
  input wire logic clk, rst_n, i_enable, i_flush, i_storage_error, i_snapshot_valid,
  output logic o_snapshot_ready,
  input wire logic [4:0] i_snapshot_count,
  input wire logic [1023:0] i_snapshot_data,
  output logic o_ps_write_en,
  output logic [p_addr_width-1:0] o_ps_write_addr,
  output logic [511:0] o_ps_write_data,
  output logic o_ps_read_en,
  output logic [p_addr_width-1:0] o_ps_read_addr,
  input wire logic i_ps_read_valid,
  input wire logic [511:0] i_ps_read_data,
  input wire logic i_ps_drain_ready,
  output logic o_quant_valid,
  input wire logic i_quant_ready,
  output logic [3:0] o_quant_channel,
  output logic signed [63:0] o_quant_acc,
  output logic o_busy, o_fault
);
  typedef enum logic [2:0] {IDLE, WRITE_LOW, WRITE_HIGH, READ_LOW, WAIT_LOW, READ_HIGH, WAIT_HIGH, STREAM} state_t;
  state_t state;
  logic [511:0] low_saved, high_saved, low_read, high_read;
  logic [3:0] channel;
  logic [4:0] channel_count;
  logic ps_write_en_q, ps_write_high_q;

  assign o_snapshot_ready = (state==IDLE) && i_enable && i_ps_drain_ready && !i_flush && !i_storage_error && !o_fault &&
      i_snapshot_count != 0 && i_snapshot_count <= 16;
  assign o_ps_write_en = ps_write_en_q;
  assign o_ps_write_addr = ps_write_high_q ? p_addr_width'(1) : '0;
  assign o_ps_write_data = ps_write_high_q ? high_saved : low_saved;
  assign o_ps_read_en = !i_flush && !i_storage_error && !o_fault && i_enable && i_ps_drain_ready &&
      ((state==READ_LOW) || (state==READ_HIGH));
  assign o_ps_read_addr = state==READ_HIGH ? p_addr_width'(1) : '0;
  assign o_quant_valid = state==STREAM && i_enable && !i_flush && !i_storage_error && !o_fault;
  assign o_quant_channel = channel;
  assign o_quant_acc = channel[3] ? $signed(high_read[64*channel[2:0]+:64]) :
      $signed(low_read[64*channel[2:0]+:64]);
  assign o_busy = (state!=IDLE) || ps_write_en_q || !i_ps_drain_ready;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state <= IDLE; channel <= '0; o_fault <= 1'b0;
      ps_write_en_q <= 1'b0; ps_write_high_q <= 1'b0;
    end else if (i_flush) begin
      state <= IDLE; channel <= '0; o_fault <= 1'b0;
      ps_write_en_q <= 1'b0; ps_write_high_q <= 1'b0;
    end else if (i_storage_error) begin
      state <= IDLE; channel <= '0; o_fault <= 1'b1;
      ps_write_en_q <= 1'b0; ps_write_high_q <= 1'b0;
    end else if (!o_fault) begin
      ps_write_en_q <= 1'b0;
      case (state)
        IDLE: if (i_snapshot_valid && o_snapshot_ready) begin
          low_saved <= i_snapshot_data[511:0];
          high_saved <= i_snapshot_data[1023:512];
          channel_count <= i_snapshot_count;
          ps_write_en_q <= 1'b1;
          ps_write_high_q <= 1'b0;
          state <= WRITE_LOW;
        end
        WRITE_LOW: if (i_enable) begin
          ps_write_en_q <= 1'b1;
          ps_write_high_q <= 1'b1;
          state <= WRITE_HIGH;
        end
        WRITE_HIGH: if (i_enable) begin
          ps_write_high_q <= 1'b0;
          state <= READ_LOW;
        end
        READ_LOW: if (i_enable && i_ps_drain_ready) state <= WAIT_LOW;
        WAIT_LOW: begin
          if (i_ps_read_valid) begin low_read <= i_ps_read_data; state <= READ_HIGH; end
          else if (!i_enable) state <= READ_LOW;
        end
        READ_HIGH: if (i_enable && i_ps_drain_ready) state <= WAIT_HIGH;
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
    end else begin
      ps_write_en_q <= 1'b0;
    end
  end
endmodule
`default_nettype wire
