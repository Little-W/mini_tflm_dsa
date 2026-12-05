// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 先归并下一核位置、下一行和连续读取三个地址来源，再选择描述符及当前地址。
// 描述符候选完成内部选择后只经过最后一级与或，所有选择位均保留掩码归并语义。
(* keep_hierarchy = "yes" *)
module conv_request_address_select #(
  parameter int unsigned p_width = 32
) (
  input wire logic [4:0] i_select, // 描述符、下一核位置、下一行、连续读取和当前地址的选择位
  input wire logic [4:0][p_width-1:0] i_data, // 五种来源的完整地址候选
  output logic [p_width-1:0] o_data // 进入请求寄存器的完整地址
);
  (* keep = "true" *) logic [p_width-1:0] running_group;

  for (genvar bit_index = 0; bit_index < p_width; bit_index++) begin : g_bit
    assign running_group[bit_index] =
        (i_select[1] && i_data[1][bit_index]) ||
        (i_select[2] && i_data[2][bit_index]) ||
        (i_select[3] && i_data[3][bit_index]);
    assign o_data[bit_index] = running_group[bit_index] ||
        (i_select[0] && i_data[0][bit_index]) ||
        (i_select[4] && i_data[4][bit_index]);
  end
endmodule

`default_nettype wire
