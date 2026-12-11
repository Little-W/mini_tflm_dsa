// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none
// 根据实际计算、窗口与共享存储参数确定十六位空间运算是否可用。
module s16_spatial_qualification #(
  parameter bit p_enabled=1'b0,
  parameter bit p_vector_capable=1'b0,
  parameter bit p_shared_capable=1'b0,
  parameter int p_tile=16,
  parameter int p_pe_count=8,
  parameter int p_bus_width=64,
  parameter int p_window_lanes=8,
  parameter int p_shared_banks=7
) (
  output logic o_allowed // 当前完整参数组合允许十六位空间运算。
);
  assign o_allowed=p_enabled && p_vector_capable && p_shared_capable && p_tile==16 && p_pe_count==8 &&
      p_bus_width==64 && p_window_lanes==8 && p_shared_banks==7;
endmodule
`default_nettype wire
