// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// ============================================================================
// 模块名称: conv_serial_divmod
// 功能概述: 轻量级共享 Radix-4（2-bit/cycle）串行无符号除模单元（32b / 16b -> 32b 商 + 16b 余数）。
//           提供 1 周期快速路径（dividend < divisor 或 divisor == 1），其余情况最多 16 周期完成。
//           通过预寄存 3*divisor 并在单级并行比较 {1x, 2x, 3x}，将组合深度由两级串行减法降至单级。
// 时钟复位: 单时钟域 clk，异步低有效复位 rst_n。
// 综合说明: 100% ASIC-First 可综合 SystemVerilog，全部端口显式声明 wire。
// ============================================================================
module conv_serial_divmod (
  input  wire        clk,         // 工作时钟
  input  wire        rst_n,       // 异步低有效复位
  input  wire        i_start,     // 启动除模运算脉冲
  input  wire [31:0] i_dividend,  // 32 位无符号被除数
  input  wire [15:0] i_divisor,   // 16 位无符号除数
  output wire        o_busy,      // 运算进行中标志
  output wire        o_done,      // 运算完成单拍脉冲
  output wire [31:0] o_quotient,  // 32 位商输出
  output wire [15:0] o_remainder  // 16 位余数输出
);
  logic        busy_q;
  logic        done_q;
  logic [4:0]  step_q;
  logic [31:0] quot_q;
  logic [16:0] rem_q;
  logic [15:0] div_q;
  logic [17:0] div_3x_q; // 预寄存 3*div_q，用于单级并行 Radix-4 试商

  logic [18:0] r2_val;
  logic [18:0] diff_1x;
  logic [18:0] diff_2x;
  logic [18:0] diff_3x;
  logic [1:0]  q_bits_nxt;
  logic [16:0] rem_nxt;

  always_comb begin
    r2_val  = {1'b0, rem_q[15:0], quot_q[31:30]};
    diff_1x = r2_val - {3'b000, div_q};
    diff_2x = r2_val - {2'b00, div_q, 1'b0};
    diff_3x = r2_val - {1'b0, div_3x_q};

    if (!diff_3x[18]) begin
      q_bits_nxt = 2'b11;
      rem_nxt    = diff_3x[16:0];
    end else if (!diff_2x[18]) begin
      q_bits_nxt = 2'b10;
      rem_nxt    = diff_2x[16:0];
    end else if (!diff_1x[18]) begin
      q_bits_nxt = 2'b01;
      rem_nxt    = diff_1x[16:0];
    end else begin
      q_bits_nxt = 2'b00;
      rem_nxt    = r2_val[16:0];
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      busy_q   <= 1'b0;
      done_q   <= 1'b0;
      step_q   <= 5'd0;
      quot_q   <= 32'd0;
      rem_q    <= 17'd0;
      div_q    <= 16'd1;
      div_3x_q <= 18'd3;
    end else begin
      done_q <= 1'b0;
      if (i_start) begin
        div_3x_q <= {2'b00, i_divisor} + {1'b0, i_divisor, 1'b0};
        if ((i_divisor == 16'd0) || (i_dividend < {16'd0, i_divisor})) begin
          busy_q <= 1'b0;
          done_q <= 1'b1;
          quot_q <= 32'd0;
          rem_q  <= {1'b0, i_dividend[15:0]};
          div_q  <= i_divisor;
        end else if (i_divisor == 16'd1) begin
          busy_q <= 1'b0;
          done_q <= 1'b1;
          quot_q <= i_dividend;
          rem_q  <= 17'd0;
          div_q  <= 16'd1;
        end else begin
          busy_q <= 1'b1;
          step_q <= 5'd16;
          quot_q <= i_dividend;
          rem_q  <= 17'd0;
          div_q  <= i_divisor;
        end
      end else if (busy_q) begin
        quot_q <= {quot_q[29:0], q_bits_nxt};
        rem_q  <= rem_nxt;
        if (step_q == 5'd1) begin
          busy_q <= 1'b0;
          done_q <= 1'b1;
          step_q <= 5'd0;
        end else begin
          step_q <= step_q - 5'd1;
        end
      end
    end
  end

  assign o_busy      = busy_q;
  assign o_done      = done_q;
  assign o_quotient  = quot_q;
  assign o_remainder = rem_q[15:0];
endmodule

// ============================================================================
// 模块名称: conv_stream_formatter
// 功能概述: Stage 2 流式对齐打包器。单份紧凑字节选择 + LANES 路 9-bit 有符号偏置
//           加法 + S8/S16 复用 + 越界/掩码清零，在缓存命中时维持 1 beat/cycle 满吞吐。
// 综合说明: 纯组合逻辑，100% ASIC-First，全部端口显式声明 wire。
// ============================================================================
module conv_stream_formatter #(
  parameter int LANES      = 4,
  parameter int BUS_WIDTH  = 32,
  parameter int BUS_BYTES  = BUS_WIDTH / 8,
  parameter int OFF_W      = (BUS_BYTES <= 1) ? 1 : $clog2(BUS_BYTES)
) (
  input  wire [BUS_WIDTH-1:0]  i_word_data,
  input  wire [OFF_W-1:0]      i_byte_off,
  input  wire [LANES-1:0]      i_lane_mask,
  input  wire                  i_is_pad,
  input  wire                  i_input_s16,
  input  wire signed [15:0]    i_input_offset,
  output wire signed [15:0]    o_data [LANES]
);
  logic signed [15:0] lane_out [LANES];

  always_comb begin
    for (int l = 0; l < LANES; l++) begin
      logic [OFF_W:0]    bidx_lo;
      logic [OFF_W:0]    bidx_hi;
      logic [7:0]        blo;
      logic [7:0]        bhi;
      logic [OFF_W:0]    bidx;
      logic signed [7:0] s8_val;
      logic signed [8:0] sum9;
      bidx_lo     = {1'b0, i_byte_off} + (OFF_W+1)'(l * 2);
      bidx_hi     = bidx_lo + (OFF_W+1)'(1);
      blo         = (bidx_lo < (OFF_W+1)'(BUS_BYTES)) ? i_word_data[bidx_lo[OFF_W-1:0]*8 +: 8] : 8'd0;
      bhi         = (bidx_hi < (OFF_W+1)'(BUS_BYTES)) ? i_word_data[bidx_hi[OFF_W-1:0]*8 +: 8] : 8'd0;
      bidx        = {1'b0, i_byte_off} + (OFF_W+1)'(l);
      s8_val      = (bidx < (OFF_W+1)'(BUS_BYTES)) ? $signed(i_word_data[bidx[OFF_W-1:0]*8 +: 8]) : 8'sd0;
      sum9        = $signed({s8_val[7], s8_val}) + $signed(i_input_offset[8:0]);
      lane_out[l] = 16'sd0;
      if (!i_is_pad && i_lane_mask[l]) begin
        if (i_input_s16) begin
          lane_out[l] = $signed({bhi, blo});
        end else begin
          lane_out[l] = {{7{sum9[8]}}, sum9};
        end
      end
    end
  end

  for (genvar g = 0; g < LANES; g++) begin : g_out
    assign o_data[g] = lane_out[g];
  end
endmodule

`default_nettype wire
