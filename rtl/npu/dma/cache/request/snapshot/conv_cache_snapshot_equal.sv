// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 模块名称：conv_cache_snapshot_equal
// 模块功能：比较两个缓存地址或标签字段，输出完整宽度的相等判定结果。
// 时钟与复位：纯组合逻辑模块，无时钟与复位。
// 关键时序优化：
//   采用 3 位分组 LUT6 相等比较 + 6 输入分层平衡与树结构（两级 LUT 归并），
//   避免综合面积回收将宽位宽相等比较串行化为 6~7 级链式 LUT。
module conv_cache_snapshot_equal #(
  parameter int p_width = 30
) (
  input wire logic [p_width-1:0] i_a, // 第一个比较字段
  input wire logic [p_width-1:0] i_b, // 第二个比较字段
  output logic o_equal // 比较操作数相等
);
  if (p_width <= 3) begin : g_narrow
    assign o_equal = (i_a == i_b);
  end else begin : g_balanced_tree
    localparam int p_groups = (p_width + 2) / 3;
    (* keep = "true" *) logic [p_groups-1:0] group_eq;
    for (genvar g = 0; g < p_groups; g++) begin : g_l1
      localparam int p_first = g * 3;
      localparam int p_bits = (p_width - p_first < 3) ? (p_width - p_first) : 3;
      assign group_eq[g] = (i_a[p_first +: p_bits] == i_b[p_first +: p_bits]);
    end

    if (p_groups <= 6) begin : g_l2_direct
      assign o_equal = &group_eq;
    end else begin : g_l2_tree
      localparam int p_mid = (p_groups + 5) / 6;
      (* keep = "true" *) logic [p_mid-1:0] mid_eq;
      for (genvar m = 0; m < p_mid; m++) begin : g_mid
        localparam int p_mfirst = m * 6;
        localparam int p_mbits = (p_groups - p_mfirst < 6) ? (p_groups - p_mfirst) : 6;
        assign mid_eq[m] = &group_eq[p_mfirst +: p_mbits];
      end
      assign o_equal = &mid_eq;
    end
  end
endmodule

`default_nettype wire
