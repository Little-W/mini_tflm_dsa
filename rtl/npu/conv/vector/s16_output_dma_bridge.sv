// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none
// 将十六位结果打包并通过共享 DMA 写出，取消后排空已经提交的事务。
module s16_output_dma_bridge #(
  parameter int p_bus_width=64, p_channels=16,
  localparam int p_bytes=p_bus_width/8, p_count_width=$clog2(p_channels+1), p_offset_width=$clog2(p_bytes)
) (
  input wire logic clk, rst_n, i_flush, i_dma_abort, i_start,
  output logic o_start_ready,
  input wire logic [31:0] i_base,
  input wire logic [p_count_width-1:0] i_count,
  input wire logic i_data_valid,
  output logic o_data_ready,
  input wire logic [p_count_width-1:0] i_channel,
  input wire logic signed [15:0] i_data,
  output logic o_dw_wr_req,
  input wire logic i_dw_wr_granted,
  output logic o_dw_wr_start,
  output logic [31:0] o_dw_wr_base, o_dw_wr_rows,
  output logic [7:0] o_dw_wr_burst_len_m1,
  output logic [p_bus_width-1:0] o_dw_src_wdata,
  output logic [p_bytes-1:0] o_dw_src_wmask,
  output logic o_dw_src_wvalid,
  input wire logic i_dw_src_wready, i_dw_wr_busy, i_dw_wr_done, i_dw_wr_error, i_dma_idle,
  output logic o_done, o_error, o_cancelled
);
  typedef enum logic [1:0] {IDLE, REQUEST, TRANSFER, DRAIN} state_t;
  state_t state;
  logic [31:0] base_saved;
  logic [7:0] total_beats, sent_beats;
  logic error_saved,cancel_saved,cancel_pending,packer_flush_pending;
  logic write_response_seen;
  logic fast_known_q,fast_cycle_known;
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
  assign o_dw_wr_start=(state==REQUEST) && i_dw_wr_granted && !i_flush && !i_dma_abort;
  assign o_dw_wr_base=base_saved;
  assign o_dw_wr_rows=32'd1;
  assign o_dw_wr_burst_len_m1=total_beats-8'd1;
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
    .o_write_last(packer_last),.o_done(unused_packer_done),.o_busy(unused_packer_busy),.o_fault(packer_fault));
  // 快速完成仅用于本事务的有效控制及传输字段均确定的情况。
  always_comb begin
    fast_cycle_known=1'b1;
    case (^{rst_n,state,i_flush,i_dma_abort})
      1'b0,1'b1: ;
      default: fast_cycle_known=1'b0;
    endcase
    case (state)
      IDLE: if (i_start && o_start_ready) begin
        case (^{i_base,i_count})
          1'b0,1'b1: ;
          default: fast_cycle_known=1'b0;
        endcase
      end
      REQUEST: begin
        case (^{i_dw_wr_granted,base_saved,total_beats,o_dw_wr_req,o_dw_wr_start,
                o_dw_wr_base,o_dw_wr_rows,o_dw_wr_burst_len_m1})
          1'b0,1'b1: ;
          default: fast_cycle_known=1'b0;
        endcase
      end
      TRANSFER: begin
        case (^{i_dw_wr_done,i_data_valid,packer_fault,packer_valid,cancel_saved,cancel_pending,
                error_saved,base_saved,total_beats,sent_beats})
          1'b0,1'b1: ;
          default: fast_cycle_known=1'b0;
        endcase
        case (i_data_valid)
          1'b0: ;
          1'b1: case (o_data_ready)
            1'b0: ;
            1'b1: case (^{i_channel,i_data})
              1'b0,1'b1: ;
              default: fast_cycle_known=1'b0;
            endcase
            default: fast_cycle_known=1'b0;
          endcase
          default: fast_cycle_known=1'b0;
        endcase
        case (o_dw_src_wvalid)
          1'b0: ;
          1'b1: begin
            case (^{i_dw_src_wready,packer_addr,packer_last,o_dw_src_wmask})
              1'b0,1'b1: ;
              default: fast_cycle_known=1'b0;
            endcase
            for (int byte_index=0;byte_index<p_bytes;byte_index++) begin
              case (o_dw_src_wmask[byte_index])
                1'b0: ;
                1'b1: case (^o_dw_src_wdata[8*byte_index+:8])
                  1'b0,1'b1: ;
                  default: fast_cycle_known=1'b0;
                endcase
                default: fast_cycle_known=1'b0;
              endcase
            end
          end
          default: fast_cycle_known=1'b0;
        endcase
        case (i_dw_wr_done)
          1'b0: ;
          1'b1: case (i_dw_wr_error)
            1'b0,1'b1: ;
            default: fast_cycle_known=1'b0;
          endcase
          default: fast_cycle_known=1'b0;
        endcase
      end
      DRAIN: begin
        case (^{i_dw_wr_busy,i_dma_idle,error_saved,cancel_saved,cancel_pending,write_response_seen})
          1'b0,1'b1: ;
          default: fast_cycle_known=1'b0;
        endcase
      end
      default: fast_cycle_known=1'b0;
    endcase
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) fast_known_q<=1'b0;
    else if (state==IDLE) begin
      if (i_start && o_start_ready) fast_known_q<=fast_cycle_known;
    end else if (!fast_cycle_known) fast_known_q<=1'b0;
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state<=IDLE;base_saved<=0;total_beats<=0;sent_beats<=0;
      error_saved<=0;cancel_saved<=0;cancel_pending<=0;packer_flush_pending<=0;write_response_seen<=0;o_done<=0;o_error<=0;o_cancelled<=0;
    end else begin
      o_done<=0;packer_flush_pending<=0;
      case (state)
        IDLE: if (i_start && o_start_ready) begin
          base_saved<={i_base[31:p_offset_width],{p_offset_width{1'b0}}};
          total_beats<=8'((32'(span_bytes)+p_bytes-1)/p_bytes);sent_beats<=0;
          error_saved<=0;cancel_saved<=0;cancel_pending<=0;write_response_seen<=0;o_error<=0;o_cancelled<=0;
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
            case ({i_dw_wr_error, sent_beats==total_beats, i_flush, i_dma_abort,
                   packer_fault, cancel_saved, cancel_pending})
              7'b0100000: write_response_seen<=1;
              default: write_response_seen<=0;
            endcase
            if (i_dw_wr_error || sent_beats!=total_beats) error_saved<=1;
            state<=DRAIN;
          end
        end
        DRAIN: begin
          if (i_flush || i_dma_abort) cancel_saved<=1;
          if (!i_dw_wr_busy && (i_dma_idle ||
              (write_response_seen && fast_known_q && fast_cycle_known && !error_saved && !cancel_saved && !cancel_pending && !i_flush && !i_dma_abort))) begin
            o_done<=1;o_error<=error_saved;o_cancelled<=cancel_saved || i_flush || i_dma_abort;state<=IDLE;
          end
        end
        default: state<=IDLE;
      endcase
    end
  end
endmodule
`default_nettype wire
