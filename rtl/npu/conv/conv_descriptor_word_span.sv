// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 检查首字偏移与描述符字节数之和是否仍位于一个读取字内。
// 低位和值与高位分类并行准备，保留完整三十二位模加和四态比较语义。
(* keep_hierarchy = "yes" *)
module conv_descriptor_word_span #(
  parameter int p_word_shift = 3
) (
  input wire logic [p_word_shift-1:0] i_offset, // 首地址在读取字内的字节偏移
  input wire logic [31:0] i_bytes, // 描述符当前行的完整字节数
  output logic o_inside // 偏移与字节数相加后的值不超过读取字大小
);
  localparam int p_word_bytes = 1 << p_word_shift;
  logic reference_inside;
  assign reference_inside = 32'(i_offset) + i_bytes <= 32'(p_word_bytes);

  if (p_word_shift > 0 && p_word_shift < 32) begin : g_split
    localparam int p_high_groups = (32-p_word_shift+5)/6;
    (* keep = 1 *) logic low_carry;
    (* keep = 1 *) logic upper_zero, high_full, low_zero;
    (* keep = 1 *) logic [p_high_groups-1:0] high_full_group;
    logic binary_inside, unused_low_equal;
    parallel_unsigned_compare #(
      .p_width(p_word_shift), .p_infer_arithmetic(1'b0)
    ) u_low_carry (
      .i_a(~i_bytes[p_word_shift-1:0]), .i_b(i_offset),
      .o_less(low_carry), .o_equal(unused_low_equal)
    );
    add_equal #(.p_width(p_word_shift)) u_low_zero (
      .i_a(i_offset), .i_b(i_bytes[p_word_shift-1:0]),
      .i_target(p_word_shift'(0)), .i_carry_in(1'b0), .o_equal(low_zero)
    );
    if (p_word_shift < 31) begin : g_upper
      zero_reduce #(.p_width(31-p_word_shift), .p_group_width(6)) u_zero (
        .i_value(i_bytes[31:p_word_shift+1]), .o_zero(upper_zero)
      );
    end else begin : g_no_upper
      assign upper_zero = 1'b1;
    end
    for (genvar group = 0; group < p_high_groups; group++) begin : g_full
      localparam int p_first = p_word_shift+6*group;
      localparam int p_count = 32-p_first < 6 ? 32-p_first : 6;
      assign high_full_group[group] = &i_bytes[p_first+:p_count];
    end
    all_reduce #(.p_width(p_high_groups)) u_high_full (
      .i_value(high_full_group), .o_all(high_full)
    );
    assign binary_inside = (high_full && low_carry) || (upper_zero &&
        (i_bytes[p_word_shift] ? (!low_carry && low_zero) : (!low_carry || low_zero)));
    always_comb begin
      o_inside = reference_inside;
      case (^{i_offset, i_bytes})
        1'b0, 1'b1: o_inside = binary_inside;
        default: begin end
      endcase
    end
  end else begin : g_complete
    assign o_inside = reference_inside;
  end
endmodule

`default_nettype wire
