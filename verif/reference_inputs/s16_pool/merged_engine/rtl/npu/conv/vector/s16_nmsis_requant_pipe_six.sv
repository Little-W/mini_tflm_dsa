`timescale 1ns/1ps
`default_nettype none
// 六级流水实现 NMSIS 的 Q15 乘数缩减、六十四位缩放和十六位裁剪。
module s16_nmsis_requant_pipe_six (
  input wire logic clk, // 工作时钟。
  input wire logic rst_n, // 低有效复位，清除全部有效位。
  input wire logic i_flush, // 取消全部在途结果。
  input wire logic i_en, // 流水共同推进使能。
  input wire logic i_valid, // 输入量化任务有效。
  input wire logic [4:0] i_tag, // 输入像素槽及通道标签。
  input wire logic signed [63:0] i_acc, // 包含偏置的六十四位累加值。
  input wire logic signed [31:0] i_multiplier, // 原始有符号 Q31 乘数。
  input wire logic signed [6:0] i_shift, // 量化位移，支持负三十一至正七。
  input wire logic signed [15:0] i_activation_min, // 十六位激活下限。
  input wire logic signed [15:0] i_activation_max, // 十六位激活上限。
  output logic o_valid, // 输出数据和标签有效。
  output logic [4:0] o_tag, // 输出像素槽及通道标签。
  output logic o_error, // 输入累加值或位移超出 NMSIS 规定范围。
  output logic signed [15:0] o_result // 最近偶数舍入并限幅后的输出。
);
  logic [5:0] valid;
  logic [4:0] tags[6];
  logic [5:0] errors;
  logic [31:0] multiplier_magnitude;
  logic [16:0] factor_rounded;
  logic [15:0] factor_input, factor_1;
  logic [47:0] magnitude_1;
  logic negative_1, negative_2, negative_3, negative_4, negative_5;
  logic [6:0] right_1, right_2, right_3;
  logic [31:0] partial_low, partial_mid, partial_high;
  logic [63:0] product, quotient, quotient_saved;
  logic [6:0] half_index;
  logic half_bit, sticky, half_saved, sticky_saved;
  logic [31:0] quotient_low;
  logic quotient_overflow, increment_saved;
  logic [32:0] rounded;
  logic signed [15:0] min_1,min_2,min_3,min_4,min_5,max_1,max_2,max_3,max_4,max_5;
  logic signed [31:0] scaled,min_extended,max_extended;
  logic signed [15:0] clipped;
  logic input_error;

  assign input_error = (i_acc[63:47] != {17{i_acc[47]}}) ||
      (i_shift < -7'sd31) || (i_shift > 7'sd7) || (i_activation_min > i_activation_max);
  assign multiplier_magnitude = i_multiplier[31] ? (~$unsigned(i_multiplier)+32'd1) : $unsigned(i_multiplier);
  // 原始 Q31 系数先按最近偶数缩减至 Q15，正方向上限为 32767。
  assign factor_rounded = {1'b0,multiplier_magnitude[31:16]} +
      17'(multiplier_magnitude[15] && ((|multiplier_magnitude[14:0]) || multiplier_magnitude[16]));
  assign factor_input = (!i_multiplier[31] && factor_rounded > 17'd32767) ?
      16'd32767 : factor_rounded[15:0];
  assign quotient = product >> right_3;
  assign half_index = right_3-7'd1;
  assign half_bit = half_index[6] ? 1'bx : product[half_index[5:0]];
  always_comb begin
    sticky=0;
    for (int bit_index=0;bit_index<63;bit_index++) begin
      if (bit_index < (int'(right_3)-1)) sticky=sticky|product[bit_index];
    end
  end
  assign rounded = {1'b0,quotient_low}+33'(increment_saved);
  assign min_extended = {{16{min_5[15]}},min_5};
  assign max_extended = {{16{max_5[15]}},max_5};
  assign o_valid=valid[5];
  assign o_tag=tags[5];
  assign o_error=errors[5];
  always_comb begin
    if (negative_5) begin
      if (quotient_overflow || rounded >= 33'h080000000) scaled=32'sh80000000;
      else scaled=-$signed(rounded[31:0]);
    end else begin
      if (quotient_overflow || rounded >= 33'h07fffffff) scaled=32'sh7fffffff;
      else scaled=$signed(rounded[31:0]);
    end
    if (errors[4]) clipped=0;
    else if (scaled < min_extended) clipped=min_5;
    else if (scaled > max_extended) clipped=max_5;
    else clipped=scaled[15:0];
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin valid<=0;errors<=0;end
    else if (i_flush) begin valid<=0;errors<=0;end
    else if (i_en) begin valid<={valid[4:0],i_valid};errors<={errors[4:0],input_error};end
  end
  always_ff @(posedge clk) begin
    if (i_en) begin
      tags[0]<=i_tag;
      for (int stage=1;stage<6;stage++) tags[stage]<=tags[stage-1];
      magnitude_1 <= i_acc[63] ? 48'(~$unsigned(i_acc)+64'd1) : i_acc[47:0];
      factor_1 <= factor_input;
      negative_1 <= i_acc[63]^i_multiplier[31];
      right_1 <= 7'(15-$signed(i_shift));
      min_1<=i_activation_min;max_1<=i_activation_max;
      // 三个完整十六位部分积独立保存，下一周期按位置合并。
      partial_low <= magnitude_1[15:0]*factor_1;
      partial_mid <= magnitude_1[31:16]*factor_1;
      partial_high <= magnitude_1[47:32]*factor_1;
      negative_2<=negative_1;right_2<=right_1;min_2<=min_1;max_2<=max_1;
      product <= {partial_high,32'b0} + {16'b0,partial_mid,16'b0} + {32'b0,partial_low};
      negative_3<=negative_2;right_3<=right_2;min_3<=min_2;max_3<=max_2;
      quotient_saved<=quotient;half_saved<=half_bit;sticky_saved<=sticky;
      negative_4<=negative_3;min_4<=min_3;max_4<=max_3;
      quotient_low<=quotient_saved[31:0];quotient_overflow<=|quotient_saved[63:32];
      increment_saved<=half_saved && (sticky_saved || quotient_saved[0]);
      negative_5<=negative_4;min_5<=min_4;max_5<=max_4;
      o_result<=clipped;
    end
  end
endmodule
`default_nettype wire
