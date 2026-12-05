// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 模块作用：并行准备普通核位置和空间窗口的填充结果，下一分块资格只控制末级选择。
(* keep_hierarchy = "yes" *)
module conv_descriptor_padding_select (
  input wire logic i_window_context, // 已保存空间窗口适用于输入描述符
  input wire logic [3:0] i_position, // 前一行、后退核列、前进核列和相同核位置的匹配结果
  input wire logic i_next_tile, // 输入描述符采用下一空间分块的首位置
  input wire logic i_skip_tap, // 输入描述符跳过一个卷积核位置
  input wire logic i_same_q, // 输入描述符保持当前归约起点
  input wire logic i_tap_wrap, // 卷积核列推进时需要换行
  input wire logic [8:0] i_padding, // 原位置、前进、换行、跳步、下一分块和四种窗口的填充结果
  output logic o_padding // 当前描述符首位置的填充结果
);
  (* keep = "true" *) logic ordinary_padding;
  (* keep = "true" *) logic window_padding;
  (* keep = "true" *) logic window_selected;

  assign ordinary_padding = i_skip_tap ? i_padding[3] : i_same_q ?
      i_padding[0] : i_tap_wrap ? i_padding[2] : i_padding[1];
  assign window_padding = i_position[0] ? i_padding[5] : i_position[3] ?
      i_padding[8] : i_position[1] ? i_padding[6] : i_padding[7];
  assign window_selected = i_window_context && (|i_position);
  assign o_padding = window_selected ? window_padding :
      i_next_tile ? i_padding[4] : ordinary_padding;
endmodule

`default_nettype wire
