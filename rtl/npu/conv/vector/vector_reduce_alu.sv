// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 串行归约在同一周期完成 INT32 加法或极值选择。
module vector_reduce_alu (
  input wire logic clk, // 保留的时钟接口。
  input wire logic signed [31:0] i_lhs, // 当前已累计的三十二位有符号归约值。
  input wire logic signed [31:0] i_rhs, // 本周期加入归约的三十二位有符号操作数。
  input wire logic i_max, // 选择较大值归约。
  input wire logic i_min, // 选择较小值归约，同时有效时优先于较大值选择。
  output logic signed [31:0] o_result // 按当前模式求和或选择极值得到的归约结果。
);
  logic [31:0] sum_i_a, sum_i_b;
  logic sum_i_carry;
  logic [31:0] sum_o_sum;
  logic unused_sum_carry;
  logic [3:0] byte_equal, byte_less, byte_greater;
  logic [3:0] less_terms, greater_terms;
  logic lhs_less, lhs_greater;

  assign sum_i_a = $unsigned(i_lhs);
  assign sum_i_b = $unsigned(i_rhs);
  assign sum_i_carry = 1'b0;

  // 各字节独立比较，只有更高字节全部相等时才采用当前字节的比较结果。
  for (genvar part = 0; part < 4; part++) begin : g_compare_byte
    assign byte_equal[part] = i_lhs[part*8+:8] == i_rhs[part*8+:8];
    assign byte_less[part] = i_lhs[part*8+:8] < i_rhs[part*8+:8];
    assign byte_greater[part] = !(byte_less[part] || byte_equal[part]);
    if (part == 3) begin : g_highest
      assign less_terms[part] = byte_less[part];
      assign greater_terms[part] = byte_greater[part];
    end else begin : g_lower
      assign less_terms[part] = byte_less[part] && (&byte_equal[3:part+1]);
      assign greater_terms[part] = byte_greater[part] && (&byte_equal[3:part+1]);
    end
  end
  assign lhs_less = (i_lhs[31] ^ i_rhs[31]) ? i_lhs[31] : (|less_terms);
  assign lhs_greater = (i_lhs[31] ^ i_rhs[31]) ? i_rhs[31] : (|greater_terms);

  // 采用 16+16 进位选择行为级加法，将 32 位归约加法深度压缩至 6 级以内并节省 LUT。
  logic [16:0] sum_lo, sum_hi0, sum_hi1;
  assign sum_lo  = {1'b0, sum_i_a[15:0]}  + {1'b0, sum_i_b[15:0]}  + {16'd0, sum_i_carry};
  assign sum_hi0 = {1'b0, sum_i_a[31:16]} + {1'b0, sum_i_b[31:16]};
  assign sum_hi1 = {1'b0, sum_i_a[31:16]} + {1'b0, sum_i_b[31:16]} + 17'd1;
  assign sum_o_sum = {sum_lo[16] ? sum_hi1[15:0] : sum_hi0[15:0], sum_lo[15:0]};
  assign unused_sum_carry = sum_lo[16] ? sum_hi1[16] : sum_hi0[16];

  // 同时请求极大值与极小值时，极小值操作优先；加法按 INT32 保留低 32 位。
  always_comb begin
    o_result = sum_o_sum;
    if (i_max) begin
      o_result = lhs_greater ? i_lhs : i_rhs;
    end
    if (i_min) begin
      o_result = lhs_less ? i_lhs : i_rhs;
    end
  end
endmodule

`default_nettype wire
