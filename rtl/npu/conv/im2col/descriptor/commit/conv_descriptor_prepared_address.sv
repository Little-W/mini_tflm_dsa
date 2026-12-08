// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// =============================================================================
// 模块名：conv_descriptor_prepared_address
// 功能描述：
//   在描述符接收边沿选择已提前计算完成的首个字节地址；仿真模式下保留未知态
//   （X 态）按操作类型逐位传播的参考路径，综合模式下直接透传已选候选地址。
// =============================================================================
module conv_descriptor_prepared_address (
  input  wire logic [31:0] i_base,            // 按描述符来源选择的地址起点
  input  wire logic [31:0] i_candidate,       // 并行候选已经完成的首个字节地址
  input  wire logic [9:0]  i_operation,       // 描述符保存的十种地址操作选择
  input  wire logic [31:0] i_tap_step_bytes,  // 相邻核列之间的字节步长
  input  wire logic [31:0] i_tap_wrap_bytes,  // 核列回绕时的字节步长
  input  wire logic [31:0] i_tap_pair_bytes,  // 相邻核行之间的字节步长
  output logic [31:0]      o_address          // 接收边沿保存的完整首地址
);

`ifdef SYNTHESIS
  logic unused_reference_inputs;
  assign unused_reference_inputs = ^{i_base, i_operation, i_tap_step_bytes, i_tap_wrap_bytes, i_tap_pair_bytes};
  assign o_address = i_candidate;
`else
  logic [31:0] selected_delta;
  logic [31:0] reference_address;
  logic        selected_carry;
  logic        unused_carry;

  always_comb begin
    selected_delta = 32'd0;
    selected_carry = 1'b0;
    unique case (1'b1)
      i_operation[1], i_operation[7]: selected_delta = i_tap_step_bytes;
      i_operation[2]:                 selected_delta = i_tap_wrap_bytes;
      i_operation[3]:                 selected_delta = i_tap_step_bytes << 1;
      i_operation[4]:                 selected_delta = i_tap_pair_bytes;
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

  assign {unused_carry, reference_address} =
    {1'b0, i_base} + {1'b0, selected_delta} + {32'd0, selected_carry};

  always_comb begin
    o_address = reference_address;
    case (^{i_base, i_candidate, i_operation, i_tap_step_bytes, i_tap_wrap_bytes, i_tap_pair_bytes})
      1'b0, 1'b1: o_address = i_candidate;
      default: begin end
    endcase
  end
`endif

endmodule

`default_nettype wire
