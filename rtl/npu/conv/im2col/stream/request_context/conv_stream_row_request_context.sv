// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 模块作用：提前归并下一行读取的静态条件和输出阶段，字命中仅控制末级请求资格。
(* keep_hierarchy = "yes" *)
module conv_stream_row_request_context (
  input wire logic [5:0] i_condition, // 地址有效、块结束、仍有下一行、行基址有效、普通坐标和非填充条件
  input wire logic [2:0] i_phase, // 等待读取、补零输出和数据输出的阶段有效位
  input wire logic i_word_hit, // 下一行数据已经位于可复用的缓存字中
  output logic o_eligible, // 当前输出结束后需要读取下一行数据
  output logic o_context // 运行阶段允许采用下一行请求的地址和坐标
);
  (* keep = "true" *) logic base_ready;
  (* keep = "true" *) logic phase_ready;

  assign base_ready = &i_condition;
  assign phase_ready = base_ready && (|i_phase);
  assign o_eligible = base_ready && !i_word_hit;
  assign o_context = phase_ready && !i_word_hit;
endmodule

`default_nettype wire
