// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 配置准备与后台操作分别检查六个状态位，再合并描述符接收的静态许可。
(* keep_hierarchy = "yes" *)
module conv_descriptor_static_ready (
  input wire logic [2:0] i_config_phase, // 配置参数计算阶段
  input wire logic [1:0] i_address_phase, // 地址步长准备阶段
  input wire logic i_configured, // 当前卷积配置已经保存
  input wire logic i_error, // 当前任务存在错误
  input wire logic [4:0] i_pending, // 预测计算、预测配置及缓存配置的五项等待状态
  output logic o_ready // 当前配置允许接收描述符
);
  (* keep = "true" *) logic [1:0] group_ready;
  assign group_ready[0] = !(|{i_config_phase, i_address_phase, !i_configured});
  assign group_ready[1] = !(|{i_error, i_pending});
  assign o_ready = &group_ready;
endmodule

`default_nettype wire
