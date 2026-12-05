// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 各固定步长并行计算数据字匹配，传输长度仅参与末级分组选择。
(* keep_hierarchy = "yes" *)
module conv_stream_step_hit #(
  parameter int unsigned p_steps = 9,
  parameter int unsigned p_tags = 3,
  parameter int unsigned p_tag_width = $clog2(p_tags)
) (
  input wire logic [p_steps-1:0] i_select, // 当前传输长度的独热选择
  input wire logic [p_steps-1:0][p_tag_width-1:0] i_tag, // 各固定步长对应的数据字编号
  input wire logic [p_steps-1:0] i_boundary, // 各固定步长到达当前数据字边界
  input wire logic [p_tags-1:0] i_equal, // 各数据字编号与所选保存字的标签匹配结果
  input wire logic i_wait, // 当前运行项直接使用缓存响应
  input wire logic i_valid, // 保存字或描述符转发数据有效
  input wire logic i_aligned, // 所选保存字地址处于完整数据字边界
  input wire logic i_reference, // 完整逐步长选择的四态匹配结果
  output logic o_hit // 本次传输之后仍可复用当前数据来源
);
  //! 0. 辅助信号
  //! -------------

  (* keep = "true" *) logic [p_steps-1:0] step_hit;
  logic selected_hit;

  //! 1. 并行准备各步长的匹配结果
  //! -----------------------------

  for (genvar step = 0; step < p_steps; step++) begin : g_step
    logic [p_tags-1:0] tag_match;
    for (genvar tag_index = 0; tag_index < p_tags; tag_index++) begin : g_tag
      assign tag_match[tag_index] = i_tag[step] == p_tag_width'(tag_index) && i_equal[tag_index];
    end
    assign step_hit[step] = (i_wait && !i_boundary[step]) ||
        (!i_wait && i_valid && i_aligned && (|tag_match));
  end

  //! 2. 按实际传输长度选择结果
  //! ---------------------------

  onehot_mux #(.p_choices(p_steps), .p_width(1), .p_preserve_groups(1'b1)) u_select (
    .i_select(i_select), .i_data(step_hit), .o_data(selected_hit)
  );
  always_comb begin
    o_hit = i_reference;
    case (^{i_select, i_tag, i_boundary, i_equal, i_wait, i_valid, i_aligned, i_reference})
      1'b0, 1'b1: o_hit = selected_hit;
      default: ;
    endcase
  end
endmodule

`default_nettype wire
