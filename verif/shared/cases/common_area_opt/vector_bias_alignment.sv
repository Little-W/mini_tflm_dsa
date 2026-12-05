`default_nettype none
// 计算可选偏置地址是否满足四字节对齐。
module vector_bias_alignment_reference (
  input wire logic [31:0] i_bias_base, // 可选偏置数组的字节地址。
  output logic o_aligned // 地址为零或满足四字节对齐。
);
  always_comb begin
    o_aligned = 1'b1;
    if (i_bias_base != 0) o_aligned = i_bias_base[1:0] == 0;
  end
endmodule

// 零地址天然满足对齐，未知值输入保留原始条件判断的行为。
module vector_bias_alignment_candidate (
  input wire logic [31:0] i_bias_base, // 可选偏置数组的字节地址。
  output logic o_aligned // 地址为零或满足四字节对齐。
);
  always_comb begin
    o_aligned = 1'b1;
    case (^i_bias_base)
      1'b0, 1'b1: o_aligned = i_bias_base[1:0] == 2'b00;
      default: if (i_bias_base != 0) o_aligned = i_bias_base[1:0] == 2'b00;
    endcase
  end
endmodule
`default_nettype wire
