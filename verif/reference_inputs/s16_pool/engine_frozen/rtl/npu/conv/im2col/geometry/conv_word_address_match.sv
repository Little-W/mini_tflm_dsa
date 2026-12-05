// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 正常步长和回绕步长分别计算数据字匹配，回绕标志只选择已经完成的比较结果。
module conv_word_address_match #(
  parameter int unsigned p_word_shift = 3
) (
  input wire logic [31:0] i_base, // 当前读取位置的完整字节基址
  input wire logic [1:0][31:0] i_delta, // 正常推进与回绕推进的两个字节位移
  input wire logic i_wrap, // 当前推进使用回绕位移
  input wire logic [31:p_word_shift] i_target, // 待匹配数据字的保存标签
  output logic o_equal // 推进后的字节地址属于目标数据字
);
  logic [1:0] candidate_equal;
  logic [31:0] reference_address;
  assign reference_address = i_base + (i_wrap ? i_delta[1] : i_delta[0]);
  for (genvar candidate = 0; candidate < 2; candidate++) begin : g_candidate
    logic [p_word_shift:0] low_sum;
    assign low_sum = {1'b0, i_base[p_word_shift-1:0]} +
        {1'b0, i_delta[candidate][p_word_shift-1:0]};
    (* keep_hierarchy = "yes" *) add_equal #(
      .p_width(32-p_word_shift), .p_preserve_bits(1'b1), .p_late_carry(1'b1)
    ) u_match (
      .i_a(i_base[31:p_word_shift]), .i_b(i_delta[candidate][31:p_word_shift]),
      .i_target(i_target), .i_carry_in(low_sum[p_word_shift]), .o_equal(candidate_equal[candidate])
    );
  end
  always_comb begin
    o_equal = reference_address[31:p_word_shift] == i_target;
    case (^{i_base, i_delta, i_wrap, i_target})
      1'b0, 1'b1: o_equal = i_wrap ? candidate_equal[1] : candidate_equal[0];
      default: ;
    endcase
  end
endmodule

`default_nettype wire
