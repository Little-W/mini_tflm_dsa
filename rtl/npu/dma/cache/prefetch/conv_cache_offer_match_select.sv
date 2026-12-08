// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 模块名称：conv_cache_offer_match_select
// 模块功能：在正常读取与复位读取路径之间选择预先计算的预取组号匹配结果。
// 时钟与复位：纯组合逻辑模块，接收低有效复位 `rst_n` 作为选择条件。
// 关键时序优化：移除 `keep_hierarchy` 约束，允许综合工具将 `i_capture` 合并入单级 LUT6。
module conv_cache_offer_match_select #(
  parameter bit p_capture_matches = 1'b1
) (
  input wire logic rst_n, // 低有效复位
  input wire logic i_capture, // 本周期保存候选字段
  input wire logic i_current_match, // 当前字段的地址匹配结果
  input wire logic i_reset_captured_match, // 复位期间新字段的匹配结果
  input wire logic i_reset_held_match, // 复位期间保存字段的匹配结果
  output logic o_match // 所选字段匹配结果
);
  assign o_match = rst_n ?
      ((i_capture == p_capture_matches) || i_current_match) :
      (i_capture ? i_reset_captured_match : i_reset_held_match);
endmodule

`default_nettype wire
