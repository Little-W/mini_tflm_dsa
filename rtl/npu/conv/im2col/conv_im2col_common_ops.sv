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
      busy_q <= 1'b0;
      done_q <= 1'b0;
      step_q <= 5'd0;
    end else begin
      done_q <= 1'b0;
      if (i_start) begin
        if ((i_divisor == 16'd0) || (i_dividend < {16'd0, i_divisor}) || (i_divisor == 16'd1)) begin
          busy_q <= 1'b0;
          done_q <= 1'b1;
        end else begin
          busy_q <= 1'b1;
          step_q <= 5'd16;
        end
      end else if (busy_q) begin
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

  always_ff @(posedge clk) begin
    if (i_start) begin
      div_3x_q <= {2'b00, i_divisor} + {1'b0, i_divisor, 1'b0};
      if ((i_divisor == 16'd0) || (i_dividend < {16'd0, i_divisor})) begin
        quot_q <= 32'd0;
        rem_q  <= {1'b0, i_dividend[15:0]};
        div_q  <= i_divisor;
      end else if (i_divisor == 16'd1) begin
        quot_q <= i_dividend;
        rem_q  <= 17'd0;
        div_q  <= 16'd1;
      end else begin
        quot_q <= i_dividend;
        rem_q  <= 17'd0;
        div_q  <= i_divisor;
      end
    end else if (busy_q) begin
      quot_q <= {quot_q[29:0], q_bits_nxt};
      rem_q  <= rem_nxt;
    end
  end

  assign o_busy      = busy_q;
  assign o_done      = done_q;
  assign o_quotient  = quot_q;
  assign o_remainder = rem_q[15:0];
endmodule

// ============================================================================
// 模块名称: conv_stream_formatter
// 功能概述: Stage 2 流式对齐打包器。共享单份两级字节右旋网络（S8 与 S16 复用同一组旋转字节，
//           消除 S16 重复的 8:1 字节多路选择器）+ LANES 路 9-bit 有符号偏置加法 + 越界清零。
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
  logic [7:0] rot_byte [BUS_BYTES];

  if (BUS_BYTES == 8 && OFF_W == 3) begin : g_rot_64b
    wire [63:0] rot_hi = i_byte_off[2] ? {i_word_data[31:0], i_word_data[63:32]} : i_word_data;
    for (genvar k = 0; k < 8; k++) begin : g_b
      always_comb begin
        unique case (i_byte_off[1:0])
          2'd0: rot_byte[k] = rot_hi[8 * ((k + 0) & 7) +: 8];
          2'd1: rot_byte[k] = rot_hi[8 * ((k + 1) & 7) +: 8];
          2'd2: rot_byte[k] = rot_hi[8 * ((k + 2) & 7) +: 8];
          2'd3: rot_byte[k] = rot_hi[8 * ((k + 3) & 7) +: 8];
        endcase
      end
    end
  end else begin : g_rot_gen
    for (genvar k = 0; k < BUS_BYTES; k++) begin : g_b
      wire [OFF_W-1:0] bidx = i_byte_off + OFF_W'(k);
      assign rot_byte[k] = i_word_data[bidx * 8 +: 8];
    end
  end

  for (genvar l = 0; l < LANES; l++) begin : g_lane
    wire signed [7:0]  s8_val = $signed(rot_byte[l % BUS_BYTES]);
    wire signed [8:0]  sum9   = $signed({s8_val[7], s8_val}) + $signed(i_input_offset[8:0]);
    wire signed [15:0] s8_ext = {{7{sum9[8]}}, sum9};
    wire               en     = !i_is_pad && i_lane_mask[l];

    if ((2 * l + 1) < BUS_BYTES) begin : g_s16_capable
      wire [7:0] blo = rot_byte[2 * l];
      wire [7:0] bhi = rot_byte[2 * l + 1];
      assign o_data[l] = en ? (i_input_s16 ? $signed({bhi, blo}) : s8_ext) : 16'sd0;
    end else begin : g_s8_only
      assign o_data[l] = en ? s8_ext : 16'sd0;
    end
  end
endmodule

`default_nettype wire
