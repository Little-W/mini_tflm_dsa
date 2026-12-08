// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 模块名称：conv_cache_offer_duplicate
// 模块功能：并行检查当前预取片段和下一片段在缓存与预取队列中的重复标签，输出片段选择与重复标志。
// 时钟与复位：纯组合逻辑模块，无时钟与复位。
// 关键时序优化：
//   1. 标签相等比较复用平衡分组比较模块 `conv_cache_snapshot_equal`，避免长串行比较链；
//   2. 多条目匹配结果采用分层平衡或树归并，将组合逻辑深度由 9 级压缩至 5 级以内。
module conv_cache_offer_duplicate #(
  parameter int p_tag_width = 25,
  parameter int p_entries = 10
) (
  input wire logic i_fill_active, // 当前存在尚未完成的填充
  input wire logic [p_tag_width-1:0] i_fill_tag, // 在途填充的完整缓存行标签
  input wire logic [1:0][p_tag_width-1:0] i_offer_tag, // 当前片段和下一片段的标签
  input wire logic [1:0][p_entries-1:0] i_valid, // 两个片段各自可参与比较的条目有效位
  input wire logic [1:0][p_entries-1:0][p_tag_width-1:0] i_tag, // 缓存和预取队列中的条目标签
  input wire logic i_next_fragment, // 下一片段有效
  output logic o_choose_next, // 当前片段重复时选择下一片段
  output logic o_duplicate // 选中片段已经驻留或正在填充
);
  logic [1:0] fill_match, duplicate;
  for (genvar fragment = 0; fragment < 2; fragment++) begin : g_fragment
    logic [p_entries-1:0] entry_tag_eq;
    logic [p_entries-1:0] confirmed_match;
    localparam int p_or_groups = (p_entries + 5) / 6;
    logic [p_or_groups-1:0] or_group;

    conv_cache_snapshot_equal #(.p_width(p_tag_width)) u_fill_eq (
      .i_a(i_offer_tag[fragment]), .i_b(i_fill_tag), .o_equal(fill_match[fragment])
    );

    for (genvar entry = 0; entry < p_entries; entry++) begin : g_entry
      conv_cache_snapshot_equal #(.p_width(p_tag_width)) u_entry_eq (
        .i_a(i_offer_tag[fragment]), .i_b(i_tag[fragment][entry]),
        .o_equal(entry_tag_eq[entry])
      );
      // 只有确定有效且标签相等的条目才置位匹配，保持四态条件语义。
      always_comb begin
        confirmed_match[entry] = 1'b0;
        if (i_valid[fragment][entry] && entry_tag_eq[entry])
          confirmed_match[entry] = 1'b1;
      end
    end

    // 按 6 输入分组形成平衡或树，缩短多条目归并深度。
    for (genvar g = 0; g < p_or_groups; g++) begin : g_or_reduce
      localparam int p_first = g * 6;
      localparam int p_cnt = (p_entries - p_first < 6) ? (p_entries - p_first) : 6;
      assign or_group[g] = |confirmed_match[p_first +: p_cnt];
    end
    assign duplicate[fragment] = (i_fill_active && fill_match[fragment]) || (|or_group);
  end

  assign o_choose_next = duplicate[0] && i_next_fragment;
  always_comb begin
    o_duplicate = duplicate[0] && (!i_next_fragment || duplicate[1]);
    // 未知控制按过程条件的行为保持当前片段结果。
    case (^{duplicate, i_next_fragment})
      1'b0, 1'b1: begin end
      default: begin
        o_duplicate = duplicate[0];
        if (o_choose_next) o_duplicate = duplicate[1];
      end
    endcase
  end
endmodule

`default_nettype wire
