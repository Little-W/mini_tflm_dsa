// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 将完整格式字段按六位并行比较固定值，再归并各组的不匹配结果。
// 各组直接接收原始字段，常量各位的极性包含在本组比较函数中。
(* keep_hierarchy = "yes" *)
module conv_im2col_format_match #(
  parameter int unsigned p_width = 117, // 完整格式字段的总位数
  parameter logic [p_width-1:0] p_match = '0 // 各输入位需要匹配的固定值
) (
  input wire logic [p_width-1:0] i_value, // 按固定顺序连接的完整原始字段
  output logic o_match // 所有字段均符合固定值时有效
);
  localparam int unsigned p_group_width = 6;
  localparam int unsigned p_groups = (p_width+p_group_width-1)/p_group_width;
  (* keep = 1 *) logic [p_groups-1:0] group_mismatch;

  for (genvar group = 0; group < p_groups; group++) begin : g_group
    localparam int unsigned p_first = group*p_group_width;
    localparam int unsigned p_count = p_width-p_first < p_group_width ?
        p_width-p_first : p_group_width;
    assign group_mismatch[group] = |(i_value[p_first+:p_count] ^ p_match[p_first+:p_count]);
  end
  zero_reduce #(.p_width(p_groups), .p_group_width(6)) u_mismatch_zero (
    .i_value(group_mismatch), .o_zero(o_match)
  );
endmodule

`default_nettype wire
