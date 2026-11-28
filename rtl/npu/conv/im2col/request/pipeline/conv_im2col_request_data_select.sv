// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 根据发出标志和连续上下文直接选择普通、首项或后续请求的数据。
// 发出条件为未知值时采用普通请求，已知单个来源保留数据中的全部四态值。
(* keep_hierarchy = "yes" *)
module conv_im2col_request_data_select #(
  parameter int unsigned p_width = 64 // 地址与像素候选的数据总位数
) (
  input wire logic i_issue, // 当前请求使用连续像素候选
  input wire logic i_continuing, // 连续候选已经建立地址游标
  input wire logic [p_width-1:0] i_normal, // 普通请求的数据
  input wire logic [p_width-1:0] i_seed, // 连续读取首项的数据
  input wire logic [p_width-1:0] i_following, // 连续读取后续项的数据
  output logic [p_width-1:0] o_data // 当前选中请求的完整数据
);
  always_comb begin
    o_data = i_normal;
    if (i_issue) begin
      o_data = ({p_width{!i_continuing}} & i_seed) |
               ({p_width{i_continuing}} & i_following);
      case (i_continuing)
        1'b0: o_data = i_seed;
        1'b1: o_data = i_following;
        default: begin end
      endcase
    end
  end
endmodule

`default_nettype wire
