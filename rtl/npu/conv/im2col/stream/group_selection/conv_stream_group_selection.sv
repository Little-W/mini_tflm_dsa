// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 解码并选择通道组范围寄存器的更新值。
module conv_stream_group_selection #(
  parameter int p_width = 9
) (
  input wire conv_im2col_frontend_pkg::st_t i_state, // 前端当前运行状态
  input wire logic i_q_nonzero, // 当前通道起点非零
  input wire logic i_prepared_valid, // 已准备的通道位置有效
  input wire logic i_group_shape, // 通道组支持按二次幂解码
  input wire logic i_group_three, // 通道组包含三个通道
  input wire logic i_q_before_limit, // 通道起点处于快速解码范围内
  input wire logic i_decode_match, // 通用解码到达通道起点
  input wire logic i_configure, // 当前周期接收配置
  input wire logic i_commit, // 当前周期接收描述符
  input wire logic i_chunk_end, // 当前传输到达输出行末
  input wire logic [7:0][p_width-1:0] i_candidate, // 八种通道范围候选值
  output logic [7:0] o_select, // 通道范围候选值选择位
  output logic [p_width-1:0] o_value // 选中的通道范围
);
  logic [3:0] decoded_source;

  conv_group_decode_select u_decode (
    .i_state(i_state), .i_q_nonzero(i_q_nonzero), .i_group_shape(i_group_shape),
    .i_prepared_valid(i_prepared_valid),
    .i_group_three(i_group_three), .i_q_before_limit(i_q_before_limit),
    .i_decode_match(i_decode_match), .o_select(decoded_source)
  );
  conv_group_range_choice u_choice (
    .i_configure(i_configure), .i_commit(i_commit), .i_decoded_source(decoded_source),
    .i_chunk_end(i_chunk_end), .o_select(o_select)
  );
  conv_stream_group_value #(.p_width(p_width)) u_value (
    .i_configure(i_configure), .i_commit(i_commit), .i_decoded_source(decoded_source),
    .i_chunk_end(i_chunk_end), .i_candidate(i_candidate), .o_value(o_value)
  );
endmodule

`default_nettype wire
