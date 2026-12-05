// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 并行检查三个输出宽度分组，将各组的零值结果归并为完整非零标志。
(* keep_hierarchy = "yes" *)
module conv_output_width_nonzero (
  input wire logic [15:0] i_width, // 输出图像的完整十六位宽度
  output logic o_nonzero // 输出宽度至少包含一个有效置位
);
  logic [2:0] group_zero;
  for (genvar group = 0; group < 3; group++) begin : g_width
    localparam int p_first = 6*group;
    localparam int p_bits = group == 2 ? 4 : 6;
    zero_reduce #(.p_width(p_bits)) u_zero (
      .i_value(i_width[p_first+:p_bits]), .o_zero(group_zero[group])
    );
  end
  assign o_nonzero = !(&group_zero);
endmodule

`default_nettype wire
