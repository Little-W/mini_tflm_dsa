// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Consolidated single-caller domain helper modules (5 modules).

// --- conv_history_row_increment.sv ---
module conv_history_row_increment (
  input wire logic [15:0] i_row,
  output logic [16:0] o_row,
  output logic o_carry
);
  assign o_row   = {1'b0, i_row} + 17'd1;
  assign o_carry = 1'b0;
endmodule

// --- conv_stream_epoch_sum.sv ---
// 按独热步长选择累加当前通道与配置偏移，输出十八位通道索引。
module conv_stream_epoch_sum #(
  parameter int p_lanes = 8,
  parameter bit p_preserve_low_output = 1'b1,
  localparam int p_low_width = p_lanes > 1 ? $clog2(p_lanes+1) : 1
) (
  input wire logic [15:0] i_offset,
  input wire logic [17:0] i_channel,
  input wire logic [p_lanes:0] i_selected,
  output logic [17:0] o_sum
);
  logic unused_preserve_low;
  assign unused_preserve_low = p_preserve_low_output;
  logic [p_low_width-1:0] step_val;
  logic any_selected;
  always_comb begin
    step_val = '0;
    any_selected = 1'b0;
    for (int step = 0; step <= p_lanes; step++) begin
      if (i_selected[step]) begin
        step_val = p_low_width'(step);
        any_selected = 1'b1;
      end
    end
    o_sum = any_selected ? ({2'b0, i_offset} + i_channel + 18'(step_val)) : 18'd0;
  end
endmodule

// --- conv_group_base_address.sv ---
// 将输入基址、像素通道乘积和组内偏移压缩为两个加数，计算完整三十二位组基址。
module conv_group_base_address (
  input wire logic [31:0] i_input_base, // 输入张量的字节基址
  input wire logic [31:0] i_channel_product, // 当前像素与通道数量的模乘积
  input wire logic [15:0] i_group_offset, // 当前通道组的元素偏移
  input wire logic i_input_s16, // 每个输入元素占用两个字节
  output logic [31:0] o_address // 按三十二位地址范围回绕的组基址
);
  logic [31:0] product_bytes, group_bytes;
  logic [31:0] sum_bits, carry_bits, prepared_address;

  // 元素大小分别作用于两个偏移，逐位压缩不依赖低位进位传播。
  assign product_bytes = i_channel_product << i_input_s16;
  assign group_bytes = {16'd0, i_group_offset} << i_input_s16;
  assign sum_bits = i_input_base ^ product_bytes ^ group_bytes;
  assign carry_bits = ((i_input_base & product_bytes) |
      (i_input_base & group_bytes) | (product_bytes & group_bytes)) << 1;
  conv_full_address_add u_sum (
    .i_a(sum_bits), .i_b(carry_bits), .o_sum(prepared_address)
  );

  // 未知输入保留完整定宽算术的传播，确定输入只经过一次完整进位计算。
  always_comb begin
    o_address = i_input_base + ((i_channel_product + 32'(i_group_offset)) << i_input_s16);
    case (^{i_input_base, i_channel_product, i_group_offset, i_input_s16})
      1'b0, 1'b1: o_address = prepared_address;
      default: ;
    endcase
  end
endmodule

// --- conv_history_wrap_select.sv ---
// 结合历史列坐标和完整和值比较，生成历史空间位置的回绕条件。
module conv_history_wrap_select (
  input wire logic i_width_nonzero, // 输出图像宽度非零
  input wire logic i_sum_last_equal, // 步进后的坐标等于历史末列坐标
  input wire logic i_last_after, // 当前比较结果位于历史末列之后
  input wire logic i_sum_wrap_equal, // 步进后的坐标等于回绕目标坐标
  input wire logic i_last_col_high, // 历史末列位于当前低位块的上方
  input wire logic i_wrap_after, // 当前比较结果位于回绕目标之后
  output logic o_wrap // 本次位置步进需要回绕
);
  assign o_wrap = i_width_nonzero &&
      ((i_sum_last_equal && !i_last_after) ||
       (i_sum_wrap_equal && (!i_last_col_high || i_wrap_after)));
endmodule

// --- conv_im2col_wrap_update_select.sv ---
// 配置、描述符和流传输按既有优先级选择已准备的回绕字段。
module conv_im2col_wrap_update_select (
  input wire logic i_configuration, // 当前周期接收新配置。
  input wire logic i_commit, // 当前周期接收描述符。
  input wire logic i_descriptor_check, // 当前状态检查已保存描述符。
  input wire logic i_stream_error, // 运行请求返回错误。
  input wire logic i_stream_accept, // 当前运行输出被接收。
  input wire logic i_running, // 当前状态属于数据输出阶段。
  input wire logic [3:0][5:0] i_candidate, // 配置、描述符、输出推进和解码的写入与回绕候选。
  output logic [2:0] o_write, // 输出行、当前核位置和初始核位置的写入资格。
  output logic [2:0] o_value // 对应三个字段的回绕值。
);
  always_comb begin
    {o_write, o_value} = '0;
    case (1'b1)
      i_configuration: {o_write, o_value} = i_candidate[0];
      i_commit: {o_write, o_value} = i_candidate[1];
      i_descriptor_check: {o_write, o_value} = '0;
      i_stream_error: {o_write, o_value} = '0;
      i_stream_accept: {o_write, o_value} = i_candidate[2];
      (!i_commit && i_running): {o_write, o_value} = '0;
      default: {o_write, o_value} = i_candidate[3];
    endcase
  end
endmodule

`default_nettype wire
