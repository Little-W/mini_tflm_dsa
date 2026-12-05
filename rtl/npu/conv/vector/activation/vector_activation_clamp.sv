// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 向量结果限幅：并行处理量化加法及两种平均池化结果。
module vector_activation_clamp (
    input  wire logic signed [31:0] cfg_output_offset,      // 输出零点偏移，量化路径使用有效低八位
    input  wire logic signed [31:0] cfg_minimum,            // 完整有符号激活下限
    input  wire logic signed [31:0] cfg_maximum,            // 完整有符号激活上限
    input  wire logic signed [63:0] i_add_rounded_value,     // 量化加法已经舍入的结果
    input  wire logic signed [7:0] i_average_floor,         // 二次幂平均池化向下取整的低八位结果
    input  wire logic signed [7:0] i_average_rounded,       // 二次幂平均池化最近偶数舍入的低八位结果
    input  wire logic signed [8:0] i_average_divided,       // 通用平均池化完成符号恢复的九位结果
    output logic [3:0][31:0] o_result                 // 四类完整限幅结果，数组下标含义见模块说明
);

    //! 0. 常量与内部信号
    //! --------------------

    localparam int p_add = 1;
    localparam int p_average_power = 2;
    localparam int p_average_divide = 3;

    (* use_dsp = "simd" *) logic signed [9:0] add_adjusted;
    logic add_below_minimum;
    logic add_above_maximum;
    logic [1:0] bound_high_zero;
    logic [1:0] bound_high_ones;
    logic signed [8:0] average_minimum;
    logic signed [8:0] average_maximum;

    (* use_dsp = "simd" *) wire [10:0] add_low_difference, add_high_difference;
    (* use_dsp = "simd" *) wire [8:0] floor_low_difference, floor_high_difference;
    (* use_dsp = "simd" *) wire [9:0] divided_low_difference, divided_high_difference;

    //! 1. 数值范围与偏移计算
    //! ------------------------

    // 各比较输入扩展一个符号位，差值最高位表示完整有效范围内的严格小于关系。
    // 独立的窄位算术保留普通加减表达式，由综合工具合并并行算术资源。
    assign add_low_difference = {add_adjusted[9],add_adjusted} - {cfg_minimum[9],cfg_minimum[9:0]};
    assign add_high_difference = {cfg_maximum[9],cfg_maximum[9:0]} - {add_adjusted[9],add_adjusted};
    assign floor_low_difference = {i_average_floor[7],i_average_floor} - {cfg_minimum[7],cfg_minimum[7:0]};
    assign floor_high_difference = {i_average_floor[7],i_average_floor} - {cfg_maximum[7],cfg_maximum[7:0]};
    assign divided_low_difference = {i_average_divided[8],i_average_divided} - {average_minimum[8],average_minimum};
    assign divided_high_difference = {average_maximum[8],average_maximum} - {i_average_divided[8],i_average_divided};

    // 加法结果保留十位有符号偏移，激活范围的高位资格与低位比较独立形成。
    assign add_adjusted = $signed(i_add_rounded_value[9:0]) +
        $signed({{2{cfg_output_offset[7]}}, cfg_output_offset[7:0]});
    assign bound_high_zero[0] = !(|cfg_minimum[30:9]);
    assign bound_high_zero[1] = !(|cfg_maximum[30:9]);
    assign bound_high_ones[0] = &cfg_minimum[30:9];
    assign bound_high_ones[1] = &cfg_maximum[30:9];
    assign add_below_minimum = cfg_minimum[31] ?
        (bound_high_ones[0] && add_low_difference[10]) :
        (!bound_high_zero[0] || add_low_difference[10]);
    assign add_above_maximum = cfg_maximum[31] ?
        (!bound_high_ones[1] || add_high_difference[10]) :
        (bound_high_zero[1] && add_high_difference[10]);
    assign average_minimum = {cfg_minimum[7], cfg_minimum[7:0]};
    assign average_maximum = {cfg_maximum[7], cfg_maximum[7:0]};

    //! 2. 各类限幅结果
    //! ------------------

    assign o_result[0] = '0;
    assign o_result[p_add] = i_add_rounded_value > 64'sd255 ? cfg_maximum :
        i_add_rounded_value < -64'sd256 ? cfg_minimum :
        add_below_minimum ? cfg_minimum : add_above_maximum ? cfg_maximum : 32'(add_adjusted);
    // 最近偶数舍入只增加零或一，先检查向下取整结果即可保持整数激活范围。
    assign o_result[p_average_power] = floor_low_difference[8] ? cfg_minimum :
        !floor_high_difference[8] ? cfg_maximum : 32'(i_average_rounded);
    assign o_result[p_average_divide] = divided_low_difference[9] ? cfg_minimum :
        divided_high_difference[9] ? cfg_maximum : 32'(i_average_divided);

endmodule

`default_nettype wire
