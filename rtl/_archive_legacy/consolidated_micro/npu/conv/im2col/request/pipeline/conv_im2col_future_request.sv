// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 等待当前数据字时，允许将同一运行项的下一次读取提前保存到已有请求寄存器。
// 一位状态记录下一次读取是否已经保存，当前输出真正推进后开始新的预约周期。
module conv_im2col_future_request #(
  parameter bit p_enabled = 1'b1
) (
  input wire logic i_clk, // 请求预约状态时钟
  input wire logic i_rst_n, // 低有效异步复位
  input wire logic [3:0] i_clear, // 配置接收、运行错误、返回错误和分块提交的清空条件
  input wire logic i_wait, // 当前运行项正在等待已有读取的响应
  input wire logic i_selected, // 当前输出推进后需要新的完整数据字
  input wire logic i_row_reserved, // 连续像素读取已经占用或即将占用请求寄存器
  input wire logic i_capture_ready, // 既有请求寄存器允许保存下一次读取
  input wire logic i_consume, // 当前运行输出在本周期被下游接收
  output logic o_issue, // 下一次读取需要保存到既有请求寄存器
  output logic o_preissued // 当前运行项的下一次读取已经保存
);
  if (p_enabled) begin : g_enabled
    logic issued_q;
    always_comb begin
      o_preissued = 1'b0;
      case (issued_q && !(|i_clear))
        1'b1: o_preissued = 1'b1;
        default: begin end
      endcase
    end
    always_comb begin
      o_issue = 1'b0;
      case (i_wait && i_selected && !i_row_reserved && !issued_q && !(|i_clear))
        1'b1: o_issue = 1'b1;
        default: begin end
      endcase
    end
    always_ff @(posedge i_clk or negedge i_rst_n) begin
      if (!i_rst_n) issued_q <= 1'b0;
      else if ((|i_clear) || i_consume) issued_q <= 1'b0;
      else if (o_issue && i_capture_ready) issued_q <= 1'b1;
    end
  end else begin : g_disabled
    assign o_issue = 1'b0;
    assign o_preissued = 1'b0;
  end
endmodule

`default_nettype wire
