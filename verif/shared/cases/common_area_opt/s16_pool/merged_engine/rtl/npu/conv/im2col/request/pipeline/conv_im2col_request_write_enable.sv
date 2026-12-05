// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 直接根据请求槽位与连续读取状态生成字段写入许可，保持请求有效位的原周期。
// 地址和元数据分别计算最终许可，使晚到的普通请求有效位只经过一次六输入归并。
(* keep_hierarchy = "yes" *)
module conv_im2col_request_write_enable #(
  parameter bit p_metadata = 1'b0 // 元数据模式在连续请求已经启动时保持当前事件信息
) (
  input wire logic i_capture_ready, // 请求槽位为空或当前项目可以消费、取消
  input wire logic i_lookahead_active, // 连续像素提前读取上下文有效
  input wire logic i_error, // 当前任务已经记录错误
  input wire logic i_lookahead_issue, // 连续读取候选需要保存为下一请求
  input wire logic i_request_valid, // 普通运行项或描述符需要发出请求
  input wire logic i_lookahead_preissued, // 普通运行项对应的请求已经提前发出
  output logic o_write // 当前边沿允许保存所选字段组
);
  logic request_valid, capture;

  assign request_valid = !i_error &&
      (i_lookahead_issue || (i_request_valid && !i_lookahead_preissued));
  assign capture = i_capture_ready && (!i_lookahead_active || request_valid);
  assign o_write = p_metadata ?
      capture && !(i_lookahead_active && i_lookahead_issue) : capture;
endmodule

`default_nettype wire
