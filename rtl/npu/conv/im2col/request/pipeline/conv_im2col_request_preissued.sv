// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 将已经发出请求的范围资格与配置、错误和分块提交条件在末级合并。
// 候选明确有效且各项清空条件均无效时，运行状态可以复用已经发出的请求。
(* keep_hierarchy = "yes" *)
module conv_im2col_request_preissued (
  input wire logic i_candidate, // 当前提前请求覆盖下一分块行
  input wire logic [3:0] i_clear, // 配置接收、运行错误、返回错误和分块提交的清空条件
  output logic o_preissued // 下一分块行已具备有效的提前请求
);
  always_comb begin
    o_preissued = 1'b0;
    case (i_candidate && !(|i_clear))
      1'b1: o_preissued = 1'b1;
      default: begin end
    endcase
  end
endmodule

`default_nettype wire
