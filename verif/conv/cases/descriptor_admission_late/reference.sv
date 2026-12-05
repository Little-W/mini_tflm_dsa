// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 并行准备描述符接收和提交资格，配置许可、缓存响应及快速复用标志在末级合并。
(* keep_hierarchy = "yes" *)
module conv_descriptor_response_admission_reference #(
  parameter bit p_register_descriptor = 1'b1
) (
  input  logic i_static_ready,           // 配置和准备阶段允许接收描述符
  input  logic i_idle_context,           // 空闲阶段已经满足描述符接收条件
  input  logic i_saved_output,           // 保存字或填充输出已经满足行末接收条件
  input  logic i_response_output,        // 等待缓存响应阶段已经满足行末接收条件
  input  logic i_early_output,           // 当前运行项允许提前准备下一描述符
  input  logic i_row_last,               // 当前运行项已到达最后一行
  input  logic i_chunk_end,              // 本次输出完成分块的最后一列
  input  logic i_prepared_valid,         // 准备槽保存了尚未提交的描述符
  input  logic i_error,                  // 当前任务存在错误并禁止提交准备项
  input  logic [2:0] i_commit_context,    // 空闲、保存字、缓存响应三类提交的独立前置条件
  input  logic i_fast,                   // 输入描述符可以复用已经保存的坐标上下文
  input  logic i_configure,              // 当前周期提交新的卷积配置
  input  logic i_success,                // 当前缓存响应成功
  input  logic i_failure,                // 当前缓存响应报告错误
  output logic o_ready,                 // 前端能够在当前周期接收描述符
  output logic o_commit                 // 当前空闲或输出完成条件允许提交准备项
);

  //! 0. 辅助信号
  //! -------------

  logic ordinary;
  logic output_saved, output_response;
  logic commit_saved, commit_response;
  (* keep = "true" *) logic [4:0] ready_candidate;
  (* keep = "true" *) logic [1:0] response_ready;
  (* keep = "true" *) logic [1:0] commit_candidate;
  logic reference_output;
  logic reference_commit;
  logic reference_early;
  logic reference_ready;

  //! 1. 并行准备接收候选
  //! ---------------------

  assign ordinary = !p_register_descriptor || !i_prepared_valid;
  assign output_saved = i_idle_context || (i_saved_output && i_chunk_end);
  assign output_response = i_response_output && i_chunk_end;
  assign commit_saved = i_commit_context[0] || (i_commit_context[1] && i_chunk_end);
  assign commit_response = i_commit_context[2] && i_chunk_end;
  assign commit_candidate[0] = commit_saved;
  assign commit_candidate[1] = commit_response;
  // 普通接收与需要快速上下文的接收分别准备，输入快速标志不进入候选计算。
  assign ready_candidate[0] = !i_configure && ordinary && output_saved;
  assign ready_candidate[1] = !i_configure && ordinary && output_response;
  assign ready_candidate[2] = !i_configure && output_saved && commit_saved;
  assign ready_candidate[3] = !i_configure &&
      (((output_saved || output_response) && commit_response) || (output_response && commit_saved));
  // 准备槽为空时提前接收无需等待提交，直接准备独立资格。
  assign ready_candidate[4] = p_register_descriptor && !i_prepared_valid &&
      !i_configure && i_early_output && i_chunk_end && i_row_last;

  //! 2. 合并响应状态
  //! -----------------

  assign o_commit = i_prepared_valid && !i_error &&
      (commit_candidate[0] || (i_success && commit_candidate[1]));
  assign response_ready[0] = ready_candidate[0] || (i_success && ready_candidate[1]);
  assign response_ready[1] = i_prepared_valid && !i_error &&
      (ready_candidate[2] || (i_success && ready_candidate[3]));
  assign reference_output = i_saved_output || (i_response_output && i_success);
  assign reference_commit = i_prepared_valid && !i_error && (i_commit_context[0] ||
      ((i_commit_context[1] || (i_commit_context[2] && i_success)) && i_chunk_end));
  assign reference_early = p_register_descriptor && !i_prepared_valid && i_row_last && i_early_output;
  assign reference_ready = i_static_ready && (i_idle_context || (reference_output && i_chunk_end) ||
      (reference_early && !i_failure && i_chunk_end && i_fast)) && !i_configure &&
      (ordinary || (reference_commit && i_fast));
  // 快速上下文和错误状态只参与三项响应候选的末级组合。
  always_comb begin
    o_ready = reference_ready;
    case (^{i_static_ready, i_idle_context, i_saved_output, i_response_output, i_early_output, i_row_last, i_chunk_end,
             i_prepared_valid, i_error, i_commit_context, i_fast, i_configure, i_success, i_failure})
      1'b0, 1'b1: o_ready = i_static_ready && (response_ready[0] ||
          (i_fast && (response_ready[1] || (!i_failure && ready_candidate[4]))));
      default: begin end
    endcase
  end

endmodule

`default_nettype wire
