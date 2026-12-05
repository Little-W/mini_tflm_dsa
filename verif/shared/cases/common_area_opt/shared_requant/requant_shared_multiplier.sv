// SPDX-License-Identifier: Apache-2.0
`default_nettype none
// 共用四个十六位部分积，计算完整有符号Q31乘积或NMSIS六十四位累加值乘Q15系数。
module requant_shared_multiplier #(
  parameter bit p_delayed_parameters=1'b0
) (
  input wire logic clk, // 工作时钟。
  input wire logic i_en, // 共同推进乘法流水。
  input wire logic i_wide_mode, // 选择六十四位累加值和Q15系数运算。
  input wire logic signed [31:0] i_value, // 常规Q31运算的三十二位累加值。
  input wire logic signed [63:0] i_wide_value, // NMSIS运算的六十四位累加值。
  input wire logic signed [31:0] i_multiplier, // 原始三十二位有符号乘数。
  output logic signed [63:0] o_product // 已寄存的完整有符号乘积。
);
  logic [47:0] value_q;
  logic negative_value_q, wide_q, wide_product_q, negative_product_q;
  logic signed [31:0] multiplier_q, multiplier_selected;
  logic [31:0] multiplier_magnitude;
  logic [16:0] factor_rounded;
  logic [15:0] factor;
  logic [31:0] partial_low;
  logic signed [32:0] partial_low_high, partial_high_low;
  logic signed [31:0] partial_high;
  logic [15:0] low_factor;
  logic signed [16:0] low_high_a,low_high_b,high_low_a,high_low_b;
  logic signed [15:0] high_a,high_b;
  logic [47:0] diagonal, low_high_extended, high_low_extended, upper_sum;
  logic [63:0] wide_sum;

  // 宽累加值只使用已检查的低四十八位，负数先取完整绝对值。
  always_ff @(posedge clk) begin
    if(i_en) begin
      value_q <= i_wide_mode ? (i_wide_value[63] ? 48'(~$unsigned(i_wide_value)+64'd1) : i_wide_value[47:0]) :
          {{16{i_value[31]}},i_value};
      negative_value_q <= i_wide_value[63];
      wide_q <= i_wide_mode;
    end
  end
  if(p_delayed_parameters) begin : g_delayed_multiplier
    assign multiplier_selected=i_multiplier;
  end else begin : g_saved_multiplier
    always_ff @(posedge clk) if(i_en) multiplier_q<=i_multiplier;
    assign multiplier_selected=multiplier_q;
  end
  assign multiplier_magnitude = multiplier_selected[31] ? (~$unsigned(multiplier_selected)+32'd1) : $unsigned(multiplier_selected);
  assign factor_rounded = {1'b0,multiplier_magnitude[31:16]} +
      17'(multiplier_magnitude[15] && ((|multiplier_magnitude[14:0]) || multiplier_magnitude[16]));
  assign factor = (!multiplier_selected[31] && factor_rounded>17'd32767) ? 16'd32767 : factor_rounded[15:0];
  assign low_factor = wide_q ? factor : multiplier_selected[15:0];
  assign low_high_a = wide_q ? $signed({1'b0,value_q[31:16]}) : $signed({1'b0,value_q[15:0]});
  assign low_high_b = wide_q ? $signed({1'b0,factor}) : $signed({multiplier_selected[31],multiplier_selected[31:16]});
  assign high_low_a = wide_q ? $signed({1'b0,value_q[47:32]}) : $signed({value_q[31],value_q[31:16]});
  assign high_low_b = wide_q ? $signed({1'b0,factor}) : $signed({1'b0,multiplier_selected[15:0]});
  assign high_a = wide_q ? 16'sd0 : $signed(value_q[31:16]);
  assign high_b = wide_q ? 16'sd0 : $signed(multiplier_selected[31:16]);

  // 同一组部分积寄存器由运算模式选择操作数。
  always_ff @(posedge clk) begin
    if(i_en) begin
      wide_product_q<=wide_q;
      negative_product_q<=negative_value_q ^ multiplier_selected[31];
      partial_low<=value_q[15:0]*low_factor;
      partial_low_high<=33'(low_high_a*low_high_b);
      partial_high_low<=33'(high_low_a*high_low_b);
      partial_high<=high_a*high_b;
    end
  end
  assign diagonal={partial_high,partial_low[31:16]};
  assign low_high_extended={{15{partial_low_high[32]}},partial_low_high};
  assign high_low_extended={{15{partial_high_low[32]}},partial_high_low};
  assign upper_sum=diagonal+low_high_extended+high_low_extended;
  assign wide_sum={32'b0,partial_low}+{15'b0,partial_low_high,16'b0}+{partial_high_low[31:0],32'b0};
  always_ff @(posedge clk) begin
    if(i_en) begin
      if(wide_product_q) o_product<=negative_product_q ? -$signed(wide_sum) : $signed(wide_sum);
      else o_product<=$signed({upper_sum,partial_low[15:0]});
    end
  end
endmodule
`default_nettype wire
