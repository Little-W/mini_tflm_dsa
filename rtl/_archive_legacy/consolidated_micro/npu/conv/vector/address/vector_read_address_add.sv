// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 三个无符号地址分量相加，完整保留三十四位结果。
module vector_read_address_add #(
  parameter bit p_preserve_groups = 1'b1
) (
  input wire logic clk, // 保留的时钟接口。
  input wire logic [31:0] i_base, // 读取范围的字节基址。
  input wire logic [31:0] i_offset, // 读取位置相对基址的字节偏移。
  input wire logic [15:0] i_channel, // 本次读取通道的字节偏移。
  output logic [31:0] o_address, // 三个地址分量相加后的低三十二位。
  output logic [1:0] o_carry // 完整地址和超出三十二位的两位高位。
);
  logic [33:0] base_extended, offset_extended, channel_extended;
  logic [33:0] address_fast, address_result;

  assign base_extended = {2'b00, i_base};
  assign offset_extended = {2'b00, i_offset};
  assign channel_extended = {18'd0, i_channel};
  assign address_fast = base_extended + offset_extended + channel_extended;

`ifndef SYNTHESIS
  logic [33:0] address_sum, address_carry, address_four_state;
  logic unused_address_carry;
  assign address_sum = base_extended ^ offset_extended ^ channel_extended;
  assign address_carry = ((base_extended & offset_extended) |
      (base_extended & channel_extended) | (offset_extended & channel_extended)) << 1;
  parallel_prefix_add #(.p_width(34), .p_group_width(3), .p_preserve_groups(p_preserve_groups)) u_four_state (
      .i_a(address_sum), .i_b(address_carry), .i_carry(1'b0),
      .o_sum(address_four_state), .o_carry(unused_address_carry)
  );
`endif

  always_comb begin
    address_result = address_fast;
`ifndef SYNTHESIS
    case (^{i_base, i_offset, i_channel})
      1'b0, 1'b1: begin end
      default: address_result = address_four_state;
    endcase
`endif
  end
  assign {o_carry, o_address} = address_result;
endmodule

`default_nettype wire
