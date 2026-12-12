// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Consolidated single-caller domain helper modules (3 modules).

// --- conv_runtime_coordinate_select.sv ---
// 选择输出与卷积核坐标的写入字段和值，配置、描述符、错误和运行接收保持既定优先级。
// 状态与运行候选提前准备，描述符提交只参与最后一级选择，所有字段仍在原有边沿保存。
module conv_runtime_coordinate_select #(
  parameter int unsigned p_fields = 6,
  parameter int unsigned p_width = 16
) (
  input wire logic i_cfg_write, // 当前周期接收配置并保持全部坐标。
  input wire logic i_tile_commit, // 当前周期选择描述符坐标候选。
  input wire logic i_stream_error, // 缓存响应错误使运行与状态坐标保持。
  input wire logic i_stream_accept, // 当前周期选择运行推进坐标候选。
  input wire logic [p_fields-1:0] i_descriptor_write, // 描述符候选的逐字段写入资格。
  input wire logic [p_fields-1:0][p_width-1:0] i_descriptor_data, // 描述符准备完成的完整坐标。
  input wire logic [p_fields-1:0] i_stream_write, // 运行推进候选的逐字段写入资格。
  input wire logic [p_fields-1:0][p_width-1:0] i_stream_data, // 输出行或卷积核推进后的完整坐标。
  input wire logic [p_fields-1:0] i_state_write, // 状态解码候选的逐字段写入资格。
  input wire logic [p_fields-1:0][p_width-1:0] i_state_data, // 状态解码得到的完整坐标。
  output logic [p_fields-1:0] o_write, // 当前边沿需要保存的坐标字段。
  output logic [p_fields-1:0][p_width-1:0] o_data // 与各字段写入资格对应的坐标值。
);
  logic [p_fields-1:0] runtime_write;

  // 错误优先于运行推进，逐字段资格在描述符选择前完成。
  always_comb begin
    runtime_write = i_state_write;
    if (i_stream_error) runtime_write = '0;
    else if (i_stream_accept) runtime_write = i_stream_write;

    o_write = runtime_write;
    if (i_cfg_write) o_write = '0;
    else if (i_tile_commit) o_write = i_descriptor_write;

    // 顺序 if 保留未知控制跳过分支及被选数据中的 X、Z。
    o_data = i_state_data;
    if (i_tile_commit) o_data = i_descriptor_data;
    else if (i_stream_accept) o_data = i_stream_data;
  end
endmodule

// --- conv_runtime_wrap_difference.sv ---
// 计算十六位步长减去三十三位空间跨度，用于配置阶段保存行和卷积核的回绕位移。
// 低段借位与高段两种结果并行形成，保持完整三十三位模减法及未知输入传播。
module conv_runtime_wrap_difference (
  input wire logic [15:0] i_step, // 沿列推进的无符号步长。
  input wire logic [32:0] i_span, // 已保存的完整空间跨度。
  output logic [32:0] o_difference // 步长减去跨度的三十三位回绕结果。
);
  logic [16:0] low_difference;
  logic [16:0] high_without_borrow;
  logic [16:0] high_with_borrow;
  logic [32:0] complete_difference;

  assign low_difference = {1'b0, i_step} - {1'b0, i_span[15:0]};
  assign high_without_borrow = 17'd0 - i_span[32:16];
  assign high_with_borrow = ~i_span[32:16];
  assign complete_difference = {
    low_difference[16] ? high_with_borrow : high_without_borrow,
    low_difference[15:0]
  };

  // 定宽减法遇到任意未知操作数时，完整结果均为未知值。
  always_comb begin
    case (^{i_step, i_span})
      1'b0, 1'b1: o_difference = complete_difference;
      default: o_difference = 'x;
    endcase
  end
endmodule

// --- conv_im2col_error_select.sv ---
// 配置、描述符和运行分支只在末级选择完整的错误标志。
module conv_im2col_error_select (
  input wire logic i_configuration, // 当前周期接收新配置。
  input wire logic i_commit, // 当前周期接收描述符。
  input wire logic [1:0] i_configuration_value, // 配置分支的分块错误和累计错误。
  input wire logic [1:0] i_commit_value, // 描述符分支的分块错误和累计错误。
  input wire logic [1:0] i_operation_value, // 运行分支的分块错误和累计错误。
  output logic [1:0] o_value // 按接收优先级选择的完整错误标志。
);
  assign o_value = i_configuration ? i_configuration_value :
      (i_commit ? i_commit_value : i_operation_value);
endmodule

`default_nettype wire
