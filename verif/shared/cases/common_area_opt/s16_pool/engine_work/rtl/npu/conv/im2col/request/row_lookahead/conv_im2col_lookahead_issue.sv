// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 根据当前上下文选择首项或后续项范围，并同时检查格式、运行状态和清空条件。
// 上下文状态明确有效时选择后续项范围，其余状态使用首项范围。
(* keep_hierarchy = "yes" *)
module conv_im2col_lookahead_issue (
  input wire logic i_format_ready, // 格式与分块字段满足连续读取条件
  input wire logic i_stream, // 当前运行项处于等待或输出缓存数据的阶段
  input wire logic i_active, // 已建立连续读取上下文
  input wire logic i_seed_range, // 首项符合下一行资格和行号范围
  input wire logic i_continuing_range, // 后续项位于分块和图像空间范围内
  input wire logic i_clear, // 当前周期清空连续读取状态
  output logic o_issue // 全部发出条件明确有效时保存当前候选
);
  logic selected_range;

  always_comb begin
    selected_range = i_seed_range;
    if (i_active) begin
      selected_range = i_continuing_range;
    end
  end
  always_comb begin
    o_issue = 1'b0;
    case (i_format_ready && i_stream && !i_clear && selected_range)
      1'b1: o_issue = 1'b1;
      default: begin end
    endcase
  end
endmodule

`default_nettype wire
