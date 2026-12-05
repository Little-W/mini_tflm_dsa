// SPDX-License-Identifier: Apache-2.0
`default_nettype none
// 共用四个十六位部分积，计算完整有符号Q31乘积或NMSIS六十四位累加值乘Q15系数。
module requant_shared_multiplier #(
  parameter bit p_delayed_parameters=1'b0 // 乘数在数据接收后的下一个有效时钟边沿提供。
) (
  input wire logic clk, // 工作时钟。
  input wire logic i_en, // 共同推进乘法流水。
  input wire logic i_wide_mode, // 选择六十四位累加值和Q15系数运算。
  input wire logic signed [31:0] i_value, // 常规Q31运算的三十二位累加值。
  input wire logic signed [63:0] i_wide_value, // NMSIS运算的六十四位累加值。
  input wire logic signed [31:0] i_multiplier, // 原始三十二位有符号乘数。
  input wire logic signed [31:0] i_factor_multiplier, // 宽输入对应的原始乘数。
  output logic signed [63:0] o_product // 已寄存的完整有符号乘积。
);
  logic [47:0] value_q;
  logic wide_q, wide_product_q, wide_high_sign_q;
  logic signed [31:0] multiplier_q, multiplier_selected;
  logic [15:0] signed_factor, factor_input, factor_q;
  logic [31:0] partial_low;
  logic signed [32:0] partial_low_high, partial_high_low;
  logic signed [31:0] partial_high;
  logic signed [16:0] low_a, low_b;
  logic signed [16:0] low_high_a,low_high_b,high_low_a,high_low_b;
  logic signed [15:0] high_a,high_b;
  logic [47:0] base_upper, low_high_extended, high_low_extended, upper_sum;

  // 保存累加值及宽模式符号，符号和数据随同一个使能边沿推进。
  always_ff @(posedge clk) begin
    if(i_en) begin
      value_q <= i_wide_mode ? i_wide_value[47:0] : {{16{i_value[31]}},i_value};
      wide_q <= i_wide_mode;
      wide_high_sign_q <= i_wide_value[63] && (|i_wide_value[47:0]);
    end
  end
  if(p_delayed_parameters) begin : g_delayed_multiplier
    assign multiplier_selected=i_multiplier;
    assign signed_factor=factor_input;
  end else begin : g_saved_multiplier
    always_ff @(posedge clk) if(i_en) begin
      multiplier_q<=i_multiplier;
      factor_q<=factor_input;
    end
    assign multiplier_selected=multiplier_q;
    assign signed_factor=factor_q;
  end
  // 乘数按最近偶数规则舍入为有符号Q15系数，并限制正向溢出。
  assign factor_input = (i_factor_multiplier[31:16] == 16'h7fff) ? 16'h7fff :
      i_factor_multiplier[31:16] + 16'(i_factor_multiplier[15] && ((|i_factor_multiplier[14:0]) || i_factor_multiplier[16]));
  // 宽输入含未知位时保留原乘积运算的未知值传播。
  always_comb begin
    low_a = $signed({1'b0,value_q[15:0]});
    case (^{wide_high_sign_q,value_q})
      1'b0, 1'b1: begin end
      default: if (wide_q) low_a = 'x;
    endcase
  end
  assign low_b = wide_q ? $signed({signed_factor[15],signed_factor}) :
      $signed({1'b0,multiplier_selected[15:0]});
  assign low_high_a = wide_q ? $signed({1'b0,value_q[31:16]}) : $signed({1'b0,value_q[15:0]});
  assign low_high_b = wide_q ? $signed({signed_factor[15],signed_factor}) : $signed({multiplier_selected[31],multiplier_selected[31:16]});
  assign high_low_a = wide_q ? $signed({wide_high_sign_q,value_q[47:32]}) : $signed({value_q[31],value_q[31:16]});
  assign high_low_b = wide_q ? $signed({signed_factor[15],signed_factor}) : $signed({1'b0,multiplier_selected[15:0]});
  assign high_a = wide_q ? 16'sd0 : $signed(value_q[31:16]);
  assign high_b = wide_q ? 16'sd0 : $signed(multiplier_selected[31:16]);

  // 同一组部分积寄存器由运算模式选择操作数。
  always_ff @(posedge clk) begin
    if(i_en) begin
      wide_product_q<=wide_q;
      partial_low<=32'(low_a*low_b);
      partial_low_high<=33'(low_high_a*low_high_b);
      partial_high_low<=33'(high_low_a*high_low_b);
      partial_high<=high_a*high_b;
    end
  end
  // 宽模式将最低部分积按有符号值扩展，高段使用同一组加法器。
  always_comb begin
    if (wide_product_q) begin
      base_upper = {{32{partial_low[31]}},partial_low[31:16]};
      high_low_extended = {partial_high_low[31:0],16'b0};
    end else begin
      base_upper = {partial_high,partial_low[31:16]};
      high_low_extended = {{15{partial_high_low[32]}},partial_high_low};
    end
  end
  assign low_high_extended={{15{partial_low_high[32]}},partial_low_high};
  assign upper_sum=base_upper+low_high_extended+high_low_extended;
  always_ff @(posedge clk) begin
    if(i_en) o_product<=$signed({upper_sum,partial_low[15:0]});
  end
endmodule
`default_nettype wire
