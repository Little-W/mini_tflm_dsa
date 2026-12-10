// SPDX-License-Identifier: Apache-2.0
// 有符号最近偶数舍入，移位过程同时保存保护位和舍弃位。
`default_nettype none
module vector_round_shift #(
  parameter bit REGISTER_MIDDLE = 1'b0,
  parameter bit REGISTER_INPUT = 1'b0
) (
  input wire logic clk, // 输入和中间数据寄存器使用的时钟。
  input wire logic signed [63:0] value, // 待舍入的完整有符号数值。
  input wire logic [5:0] amount, // 算术右移位数，范围为零至六十三。
  input wire logic i_sr_en = 1'b0, // ORCA-QZO 8 位随机舍入使能（0 为最近偶数舍入）。
  input wire logic [7:0] i_sr_rand8 = 8'd0, // ORCA-QZO 8 位 LFSR 均匀随机阈值。
  output logic signed [63:0] result, // 舍入后的完整有符号结果。
  output logic signed [63:0] floor_value // 算术右移后向下取整的完整有符号结果。
);
  //! 0. 内部信号
  //! ----------------

  logic signed [65:0] shift0, shift1, shift2, shift4;
  logic signed [65:0] input_shift8, input_shift16, rounded_input, shift32;
  logic signed [63:0] selected_value;
  logic [5:0] selected_amount;
  logic signed [65:0] input_shift32;
  logic signed [65:0] staged_shift, native_shift;
  logic signed [64:0] coarse_stage [0:6];
  logic [5:0] coarse_discarded;
  logic [4:0] discarded_groups;
  logic [5:0] discarded_bytes;
  logic increment;
  logic [7:0] byte_carry;
  logic [5:0] sr_shift_m8;
  logic [31:0] sr_shifted_low;
  logic [7:0] sr_frac8_comb;
  logic [7:0] sr_frac8_q;
  logic       sr_en_stage1_q;
  logic       sr_en_stage2_q;

  //! 1. 低位移位
  //! ----------------

  // 模式选择在输入边沿完成，后续移位仅由保存的数值与移位量驱动。
  if (REGISTER_INPUT) begin : g_input_register
    always_ff @(posedge clk) begin
      selected_value <= value;
      selected_amount <= amount;
      sr_en_stage1_q <= i_sr_en;
    end
  end else begin : g_input_combinational
    assign selected_value = value;
    assign selected_amount = amount;
    assign sr_en_stage1_q = i_sr_en;
  end

  // 两个低位分别保存保护位和所有更低位的非零状态。
  assign shift0 = {selected_value, 2'b00};
  assign shift1 = selected_amount[0] ? {shift0[65], shift0[65:2], (|shift0[1:0])} : shift0;
  assign shift2 = selected_amount[1] ? {{2{shift1[65]}}, shift1[65:3], (|shift1[2:0])} : shift1;
  assign shift4 = selected_amount[2] ? {{4{shift2[65]}}, shift2[65:5], (|shift2[4:0])} : shift2;
  assign input_shift8 = selected_amount[3] ? {{8{shift4[65]}}, shift4[65:9], (|shift4[8:0])} : shift4;
  assign input_shift16 = selected_amount[4] ? {{16{input_shift8[65]}}, input_shift8[65:17], (|input_shift8[16:0])} : input_shift8;

  // 各移位级分别归并新舍弃的数据位，最终一次合并，保存保护位之外的非零状态。
  assign discarded_groups[0] = selected_amount[1] && (|shift1[2:1]);
  assign discarded_groups[1] = selected_amount[2] && (|shift2[4:1]);
  assign discarded_groups[2] = selected_amount[3] && (|shift4[8:1]);
  // 每个八位片段先并行归并，使宽舍弃位归约保持平衡的组合层次。
  for (genvar part = 0; part < 2; part++) begin : g_discarded16
    assign discarded_bytes[part] = |input_shift8[8*part+1+:8];
  end
  for (genvar part = 0; part < 4; part++) begin : g_discarded32
    assign discarded_bytes[part+2] = |input_shift16[8*part+1+:8];
  end
  assign discarded_groups[3] = selected_amount[4] && (|discarded_bytes[1:0]);
  assign discarded_groups[4] = selected_amount[5] && (|discarded_bytes[5:2]);
  assign staged_shift[65:1] = selected_amount[5] ?
      {{32{input_shift16[65]}}, input_shift16[65:33]} : input_shift16[65:1];
  assign staged_shift[0] = |discarded_groups;

  // 先执行整字与整字节移位，再处理低位移位，分别归并各级舍弃位。
  assign coarse_stage[0] = {selected_value, 1'b0};
  for (genvar stage=0; stage<6; stage++) begin : g_coarse_shift
    localparam int p_select_bit = 5-stage;
    localparam int p_distance = 1 << p_select_bit;
    assign coarse_stage[stage+1] = selected_amount[p_select_bit] ?
        ($signed(coarse_stage[stage]) >>> p_distance) : coarse_stage[stage];
    assign coarse_discarded[stage] = selected_amount[p_select_bit] &&
        (|coarse_stage[stage][p_distance-1:0]);
  end
  assign native_shift = {coarse_stage[6], (|coarse_discarded)};
  // 移位量含未知位时，各级选择仍保存完整的四态传播结果。
  always_comb begin
    case (^selected_amount)
      1'b0, 1'b1: input_shift32 = native_shift;
      default: input_shift32 = staged_shift;
    endcase
  end

  //! 2. 中间数据寄存
  //! --------------------

  // ORCA-QZO 二进制补码 8 位小数部分提取（对正负数均满足 floor(v/2^s) + (frac8 > rand8) 无偏）。
  assign sr_shift_m8    = (selected_amount >= 6'd8) ? (selected_amount - 6'd8) : 6'd0;
  assign sr_shifted_low = selected_value[31:0] >> sr_shift_m8;
  assign sr_frac8_comb  = (selected_amount >= 6'd8) ? sr_shifted_low[7:0] : 8'd0;

  generate
    if (REGISTER_MIDDLE) begin : g_middle_register
      // 完整移位及保护位同时保存，舍入递增使用独立的寄存器间组合区间。
      always_ff @(posedge clk) begin
        rounded_input  <= input_shift32;
        sr_frac8_q     <= sr_frac8_comb;
        sr_en_stage2_q <= sr_en_stage1_q;
      end
    end else begin : g_middle_combinational
      assign rounded_input  = input_shift32;
      assign sr_frac8_q     = sr_frac8_comb;
      assign sr_en_stage2_q = sr_en_stage1_q;
    end
  endgenerate

  //! 3. 舍入递增
  //! ----------------

  assign shift32 = rounded_input;
  assign increment = sr_en_stage2_q ?
                     (sr_frac8_q > i_sr_rand8) :
                     (shift32[1] && (shift32[0] || shift32[2]));
  assign floor_value = $signed(shift32[65:2]);

  // 高字节产生进位时，全部较低商位均为一，最低商位已经满足舍入条件。
  // 去掉层级保留约束，直接并行归约各字节全一条件以缩短组合路径。
  logic [6:0] byte_all_ones;
  for (genvar part = 0; part < 7; part++) begin : g_byte_all_ones
    assign byte_all_ones[part] = &floor_value[part*8+:8];
  end
  assign byte_carry[0] = increment;
  for (genvar part = 1; part < 8; part++) begin : g_byte_prefix
    assign byte_carry[part] = increment && (&byte_all_ones[part-1:0]);
  end

  // 每个字节直接合并商位与舍入进位，限制进位传播范围。
  // 定宽加法保留未知商位和未知进位的完整四态传播。
  for (genvar part = 0; part < 8; part++) begin : g_increment8
    logic [7:0] byte_result;
    assign result[part*8+:8] = byte_result;
    assign byte_result = floor_value[part*8+:8] + 8'(byte_carry[part]);
  end
endmodule

`default_nettype wire
