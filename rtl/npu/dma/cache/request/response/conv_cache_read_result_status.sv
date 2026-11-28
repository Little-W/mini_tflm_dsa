// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 模块作用：并行归并响应队列与同步读取寄存结果的有效、成功和错误状态。
// 同步读取结果对应已经接收的队首请求，其返回资格不依赖本周期读取地址。
(* keep_hierarchy = "yes" *)
module conv_cache_read_result_status #(
  parameter int p_count_width = 2
) (
  input wire logic [p_count_width-1:0] i_response_count, // 已保存响应的数量
  input wire logic i_saved_error, // 响应队首保存的错误状态
  input wire logic i_read_valid, // 同步 RAM 读出结果已经保存且有效
  output logic o_valid, // 存在可以返回的数据
  output logic o_success, // 存在成功返回的数据
  output logic o_failure // 存在错误响应
);
  assign o_valid = (|i_response_count) || i_read_valid;
  assign o_success = ((|i_response_count) && !i_saved_error) || i_read_valid;
  assign o_failure = (|i_response_count) && i_saved_error;
endmodule

`default_nettype wire
