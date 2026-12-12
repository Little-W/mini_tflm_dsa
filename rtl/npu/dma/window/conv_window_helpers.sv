// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Consolidated single-caller domain helper modules (6 modules).

// --- conv_window_data_enable.sv ---
// 在接收新请求、发送后预取或错误恢复时更新准备数据，等待期间保持当前字段。
module conv_window_data_enable (
  input wire logic i_available, // 队列中存在未发送描述符
  input wire logic i_multiple, // 队列中存在多个未发送描述符
  input wire logic i_accept, // 本周期接收新请求
  input wire logic i_launch, // 本周期发送当前已准备项
  input wire logic i_failed, // 队列处于错误恢复阶段
  output logic o_enable // 准备字段需要更新
);
  logic read_available;

  assign read_available = i_multiple || (!i_launch && i_available);
  assign o_enable = (read_available && (i_launch || i_failed)) ||
      (i_accept && !read_available);
endmodule

// --- conv_window_data_select.sv ---
// 根据未发送项数量和本周期发送事件，选择预取字段或新接收请求字段。
// 读取地址已提前确定，本模块仅形成准备寄存器的末级数据选择。
module conv_window_data_select #(
  parameter int unsigned p_width = 32
) (
  input wire logic i_available, // 队列中存在未发送描述符
  input wire logic i_multiple, // 队列中存在多个未发送描述符
  input wire logic i_launch, // 本周期发送当前已准备项
  input wire logic [p_width-1:0] i_read, // 预先读取的描述符字段
  input wire logic [p_width-1:0] i_request, // 新接收请求的描述符字段
  output logic [p_width-1:0] o_value // 本周期可保存的准备字段
);
  assign o_value = (i_multiple || (!i_launch && i_available)) ? i_read : i_request;
endmodule

// --- conv_window_cols_candidates.sv ---
// 为前端保持和接收两种情况分别准备列数有效资格。
module conv_window_cols_candidates (
  input wire logic i_available, // 队列中存在可发送描述符
  input wire logic i_multiple, // 队列中有多个可发送描述符
  input wire logic i_accept, // 当前周期接收新请求
  input wire logic i_request, // 当前输入请求的列数有效资格
  input wire logic i_current, // 当前队首描述符的列数有效资格
  input wire logic i_next, // 下一个描述符的列数有效资格
  input wire logic i_saved, // 前一周期保存的列数有效资格
  output logic [1:0] o_value // 输出的列数有效资格
);
  assign o_value[0] = (i_multiple || i_available) ? i_current : (i_accept ? i_request : i_saved);
  assign o_value[1] = i_multiple ? i_next : (i_accept ? i_request : i_saved);
endmodule

// --- conv_window_cols_range.sv ---
// 检查请求列数是否处于一至配置最大列数的有效区间。
module conv_window_cols_range #(
  parameter int p_max_cols = 16
) (
  input wire logic [31:0] i_columns, // 请求中的完整列数
  output logic o_valid // 当前比较对象有效
);
  localparam logic [32:0] p_limit = {1'b0, 32'(p_max_cols)};
  localparam int unsigned p_low_width = p_limit == 0 ? 1 : $clog2(p_limit + 33'd1);
  logic high_zero, low_valid;

  // 高位归零和低位上限同时比较，保留完整三十二位无符号范围。
  if (p_low_width < 32) begin : g_high_columns
    assign high_zero = !(|i_columns[31:p_low_width]);
  end else begin : g_full_columns
    assign high_zero = 1'b1;
  end
  assign low_valid = (|i_columns[p_low_width-1:0]) &&
      i_columns[p_low_width-1:0] <= p_low_width'(p_max_cols);
  always_comb begin
    o_valid = high_zero && low_valid;
`ifndef SYNTHESIS
    if ((^i_columns) === 1'bx) o_valid = i_columns > 32'd0 && i_columns <= 32'(p_max_cols);
`endif
  end
endmodule

// --- conv_window_cols_select.sv ---
// 按当前前端握手选择已准备的列数有效资格。
module conv_window_cols_select (
  input wire logic i_frontend_valid, // 送往前端的描述符有效
  input wire logic i_frontend_ready, // 前端允许接收描述符
  input wire logic [1:0] i_candidate, // 保持和接收两种情况下的列数有效资格
  output logic o_value // 输出的列数有效资格
);
  assign o_value = (i_frontend_valid && i_frontend_ready) ? i_candidate[1] : i_candidate[0];
endmodule

// --- conv_window_prepared_flag.sv ---
// 结合队列数量、描述符接收及前端握手，形成下一周期的准备标志。
module conv_window_prepared_flag (
  input wire logic i_configure, // 当前周期接收新的任务配置
  input wire logic i_multiple, // 队列中有多个可发送描述符
  input wire logic i_available, // 队列中存在可发送描述符
  input wire logic i_frontend_valid, // 送往前端的描述符有效
  input wire logic i_frontend_ready, // 前端允许接收描述符
  input wire logic i_accept, // 当前周期接收新请求
  output logic o_prepared // 下一周期存在已准备的描述符
);
  always_comb begin
    if (i_configure) o_prepared = 1'b0;
    else o_prepared = i_multiple || i_accept ||
        (i_available && !(i_frontend_valid && i_frontend_ready));
  end
endmodule

`default_nettype wire
