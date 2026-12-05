// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 比较两个缓存地址或标签，输出完整字段的相等结果。
module conv_cache_snapshot_equal #(
  parameter int p_width = 30
) (
  input wire logic [p_width-1:0] i_a, // 第一个比较字段
  input wire logic [p_width-1:0] i_b, // 第二个比较字段
  output logic o_equal // 比较操作数相等
);
  assign o_equal = i_a == i_b;
endmodule

`default_nettype wire
