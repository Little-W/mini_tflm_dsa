// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 空闲许可与正常末次输出并行参与五输入接收函数。
// 实例边界使下游接收能力在一个组合层内取得完整许可。
(* keep_hierarchy = "yes" *)
module conv_descriptor_output_accept (
  input  wire logic i_enabled,     // 当前描述符类别允许接收或提交
  input  wire logic i_idle,        // 空闲阶段允许直接执行
  input  wire logic i_write_ready, // 下游允许接收当前输出
  input  wire logic i_chunk_end,   // 当前输出位于描述符最后一列
  input  wire logic i_output,      // 当前输出类型及末行条件满足
  output logic o_accept      // 本类别完整的接收或提交许可
);
  assign o_accept = i_enabled && (i_idle || (i_write_ready && i_chunk_end && i_output));
endmodule

`default_nettype wire
