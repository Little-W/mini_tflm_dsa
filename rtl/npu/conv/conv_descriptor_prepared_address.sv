// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 描述符接收时采用已经完成的首地址，未知输入保留按操作类型求和的逐位传播。
module conv_descriptor_prepared_address (
  input  wire logic [31:0] i_base,            // 按描述符来源选择的地址起点
  input  wire logic [31:0] i_candidate,       // 并行候选已经完成的首个字节地址
  input  wire logic [9:0] i_operation,        // 描述符保存的十种地址操作选择
  input  wire logic [31:0] i_tap_step_bytes,  // 相邻核列之间的字节步长
  input  wire logic [31:0] i_tap_wrap_bytes,  // 核列回绕时的字节步长
  input  wire logic [31:0] i_tap_pair_bytes,  // 相邻核行之间的字节步长
  output logic [31:0] o_address         // 接收边沿保存的完整首地址
);

  logic [31:0] selected_delta, reference_address;
  logic selected_carry, unused_carry;
  always_comb begin
    selected_delta = '0;
    selected_carry = 1'b0;
    unique case (1'b1)
      i_operation[1], i_operation[7]: selected_delta = i_tap_step_bytes;
      i_operation[2]: selected_delta = i_tap_wrap_bytes;
      i_operation[3]: selected_delta = i_tap_step_bytes << 1;
      i_operation[4]: selected_delta = i_tap_pair_bytes;
      i_operation[8]: begin
        selected_delta = ~i_tap_step_bytes;
        selected_carry = 1'b1;
      end
      i_operation[9]: begin
        selected_delta = ~i_tap_pair_bytes;
        selected_carry = 1'b1;
      end
      default: begin end
    endcase
  end
  parallel_prefix_add #(.p_width(32), .p_group_width(8)) u_reference (
    .i_a(i_base), .i_b(selected_delta), .i_carry(selected_carry),
    .o_sum(reference_address), .o_carry(unused_carry)
  );
  always_comb begin
    o_address = reference_address;
    case (^{i_base, i_candidate, i_operation, i_tap_step_bytes, i_tap_wrap_bytes, i_tap_pair_bytes})
      1'b0, 1'b1: o_address = i_candidate;
      default: begin end
    endcase
  end

endmodule

`default_nettype wire
