// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 保存字输出和等待缓存响应两种前置条件在末级合并，缓存内部状态独立计算。
(* keep_hierarchy = "yes" *)
module conv_descriptor_output_context (
  input wire logic i_saved, // 已保存数据或填充输出满足描述符接收条件
  input wire logic i_response, // 缓存等待阶段满足描述符接收条件
  input wire logic i_success, // 当前缓存响应成功
  output logic o_context // 当前输出阶段允许完成描述符接收
);
  assign o_context = i_saved || (i_response && i_success);
endmodule

`default_nettype wire
