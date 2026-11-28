// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 运行返回、描述符转发和保存字分别提供命中来源，完整资格在末级合并。
(* keep_hierarchy = "yes" *)
module conv_word_source_hit (
  input wire logic i_live, // 当前运行字与目标读取地址匹配
  input wire logic i_saved, // 保存字标签与目标读取地址匹配
  input wire logic i_wait, // 当前操作直接使用缓存响应
  input wire logic i_valid, // 保存的数据字或描述符转发数据有效
  input wire logic i_forward, // 当前描述符使用运行地址对应的数据字
  input wire logic i_saved_aligned, // 保存字地址位于完整数据字边界
  input wire logic i_reference, // 完整条件表达式的四态匹配结果
  output logic o_hit // 所选数据来源能够供给目标读取位置
);
  always_comb begin
    o_hit = i_reference;
    case (^{i_live, i_saved, i_wait, i_valid, i_forward, i_saved_aligned, i_reference})
      1'b0, 1'b1: o_hit = i_wait ? i_live :
          i_valid && (i_forward ? i_live : (i_saved_aligned && i_saved));
      default: ;
    endcase
  end
endmodule

`default_nettype wire
