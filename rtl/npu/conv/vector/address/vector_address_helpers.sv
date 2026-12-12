// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Consolidated single-caller domain helper modules (6 modules).

// --- vector_window_bounds.sv ---
// 检查窗口左上角坐标是否落在输入图像范围内（非负且严格小于宽高）。
module vector_window_bounds (
  input wire logic signed [33:0] i_x, // 窗口左上角的有符号列坐标。
  input wire logic signed [33:0] i_y, // 窗口左上角的有符号行坐标。
  input wire logic [15:0] i_width, // 输入图像的列数。
  input wire logic [15:0] i_height, // 输入图像的行数。
  output logic o_in_bounds // 横纵坐标均落在输入图像范围内。
);
  logic binary_in_bounds;

  assign binary_in_bounds = (i_x[33:16] == 18'd0) && (i_y[33:16] == 18'd0) &&
      (i_x[15:0] < i_width) && (i_y[15:0] < i_height);

  always_comb begin
    o_in_bounds = binary_in_bounds;
`ifndef SYNTHESIS
    case (^{i_x, i_y, i_width, i_height})
      1'b0, 1'b1: o_in_bounds = binary_in_bounds;
      default: o_in_bounds = i_x >= 34'sd0 && i_y >= 34'sd0 &&
          i_x < $signed(34'(i_width)) && i_y < $signed(34'(i_height));
    endcase
`endif
  end
endmodule

// --- vector_window_request_qualify.sv ---
// 汇合已完成范围检查的空闲槽位资格和本拍释放资格，生成窗口请求有效信号。
module vector_window_request_qualify (
  input wire logic i_idle, // 当前槽位空闲且满足请求条件。
  input wire logic i_release_enabled, // 当前槽位允许在计算发射后立即接收请求。
  input wire logic i_release, // 当前计算发射并释放对应槽位。
  output logic o_valid // 空闲或同拍释放的槽位可以发送窗口请求。
);
  assign o_valid = i_idle || (i_release_enabled && i_release);
endmodule

// --- vector_read_address_add.sv ---
// 三个无符号地址分量相加，完整保留三十四位结果。
module vector_read_address_add #(
  parameter bit p_preserve_groups = 1'b1
) (
  input wire logic clk, // 保留的时钟接口。
  input wire logic [31:0] i_base, // 读取范围的字节基址。
  input wire logic [31:0] i_offset, // 读取位置相对基址的字节偏移。
  input wire logic [15:0] i_channel, // 本次读取通道的字节偏移。
  output logic [31:0] o_address, // 三个地址分量相加后的低三十二位。
  output logic [1:0] o_carry // 完整地址和超出三十二位的两位高位。
);
  logic [33:0] base_extended, offset_extended, channel_extended;
  logic [33:0] address_fast, address_result;

  assign base_extended = {2'b00, i_base};
  assign offset_extended = {2'b00, i_offset};
  assign channel_extended = {18'd0, i_channel};
  assign address_fast = base_extended + offset_extended + channel_extended;

`ifndef SYNTHESIS
  logic [33:0] address_sum, address_carry, address_four_state;
  logic unused_address_carry;
  assign address_sum = base_extended ^ offset_extended ^ channel_extended;
  assign address_carry = ((base_extended & offset_extended) |
      (base_extended & channel_extended) | (offset_extended & channel_extended)) << 1;
  parallel_prefix_add #(.p_width(34), .p_group_width(3), .p_preserve_groups(p_preserve_groups)) u_four_state (
      .i_a(address_sum), .i_b(address_carry), .i_carry(1'b0),
      .o_sum(address_four_state), .o_carry(unused_address_carry)
  );
`endif

  always_comb begin
    address_result = address_fast;
`ifndef SYNTHESIS
    case (^{i_base, i_offset, i_channel})
      1'b0, 1'b1: begin end
      default: address_result = address_four_state;
    endcase
`endif
  end
  assign {o_carry, o_address} = address_result;
endmodule

// --- vector_read_address_select.sv ---
// 选择普通读取、Softmax 查表和池化读取的完整地址分量。
// 候选分量并行准备，末级按查表、池化、普通读取的次序选择，保留四态 if 语义。
module vector_read_address_select (
  input wire logic i_lut_read, // 当前读取 Softmax 指数查找表
  input wire logic i_pool_read, // 当前读取池化输入数据
  input wire logic [31:0] i_load_base, // 普通读取的完整字节基址
  input wire logic [31:0] i_load_offset, // 普通读取相对基址的字节偏移
  input wire logic [31:0] i_lut_base, // Softmax 查找表的字节基址
  input wire logic [7:0] i_lut_index, // Softmax 查找表中四字节表项的索引
  input wire logic [31:0] i_pool_base, // 池化输入的完整字节基址
  input wire logic [31:0] i_pool_offset, // 池化输入相对基址的字节偏移
  input wire logic [15:0] i_pool_channel, // 池化输入当前通道的字节偏移
  output logic [31:0] o_base, // 本次读取选择的完整字节基址
  output logic [31:0] o_offset, // 本次读取选择的完整字节偏移
  output logic [15:0] o_channel // 本次读取选择的通道字节偏移
);
  //! 0. 末级读取来源选择
  //! --------------------

  always_comb begin
    o_base = i_load_base;
    o_offset = i_load_offset;
    o_channel = 16'd0;
    if (i_lut_read) begin
      o_base = i_lut_base;
      o_offset = {22'd0, i_lut_index, 2'b00};
    end else if (i_pool_read) begin
      o_base = i_pool_base;
      o_offset = i_pool_offset;
      o_channel = i_pool_channel;
    end
  end
endmodule

// --- vector_interval_bound.sv ---
// 检查有符号坐标是否位于给定左闭右开区间 [i_minimum, i_maximum)。
module vector_interval_bound (
    input wire logic signed [16:0] i_coordinate, // 待检查的有符号坐标
    input wire logic signed [16:0] i_minimum, // 有效坐标区间的左端点，包含该端点
    input wire logic signed [16:0] i_maximum, // 有效坐标区间的右端点，不包含该端点
    output logic o_inside // 当前坐标处于给定的左闭右开区间
);
    assign o_inside = (i_coordinate >= i_minimum) && (i_coordinate < i_maximum);
endmodule

// --- vector_parameter_row_end.sv ---
// 判断当前 DMA 总线拍是否覆盖参数数组末尾，每个参数占四字节。
// 列索引、拍字节数和元素数保持完整三十二位运算语义，输出为当前周期组合资格。
module vector_parameter_row_end #(
    parameter int p_column_width = 6,
    parameter int p_active_width = 5,
    parameter int p_bus_bytes = 8
) (
    input wire logic [p_column_width-1:0] i_column_base, // 本拍返回数据的起始字节索引
    input wire logic [p_active_width-1:0] i_active, // 本行需要返回的四字节参数数量
    output logic o_complete // 当前完整总线拍覆盖本行末尾
);
    assign o_complete = 32'(i_column_base) + 32'(p_bus_bytes) >= (32'(i_active) << 2);
endmodule

`default_nettype wire
