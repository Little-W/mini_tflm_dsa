// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 并行准备描述符接收和提交资格，配置许可、缓存响应及快速复用标志在末级合并。
(* keep_hierarchy = "yes" *)
module conv_descriptor_response_admission #(
  parameter bit p_register_descriptor = 1'b1
) (
  input  wire logic i_static_ready,           // 配置和准备阶段允许接收描述符
  input  wire logic i_idle_context,           // 空闲阶段已经满足描述符接收条件
  input  wire logic i_saved_output,           // 保存字或填充输出已经满足行末接收条件
  input  wire logic i_response_output,        // 等待缓存响应阶段已经满足行末接收条件
  input  wire logic i_early_output,           // 当前运行项允许提前准备下一描述符
  input  wire logic i_row_last,               // 当前运行项已到达最后一行
  input  wire logic i_chunk_end,              // 本次输出完成分块的最后一列
  input  wire logic i_prepared_valid,         // 准备槽保存了尚未提交的描述符
  input  wire logic i_error,                  // 当前任务存在错误并禁止提交准备项
  input  wire logic [2:0] i_commit_context,    // 空闲、保存字、缓存响应三类提交的独立前置条件
  input  wire logic i_fast,                   // 输入描述符可以复用已经保存的坐标上下文
  input  wire logic i_configure,              // 当前周期提交新的卷积配置
  input  wire logic i_success,                // 当前缓存响应成功
  input  wire logic i_failure,                // 当前缓存响应报告错误
  output logic o_ready,                 // 前端能够在当前周期接收描述符
  output logic o_commit                 // 当前空闲或输出完成条件允许提交准备项
);

  //! 0. 辅助信号
  //! -------------

  logic ordinary, prepared_enabled;
  (* keep = "true" *) logic [2:0] prepared_candidate;
  (* keep = "true" *) logic ordinary_ready, prepared_ready, early_ready;
  (* keep = "true" *) logic [2:0] commit_candidate;
  logic reference_output;
  logic reference_commit;
  logic reference_early;
  logic reference_ready;

  //! 1. 并行准备普通接收、准备项提交和空槽提前接收
  //! -------------------------------------------------

  assign ordinary = !p_register_descriptor || !i_prepared_valid;
  assign prepared_enabled = i_prepared_valid && !i_error;
  assign ordinary_ready = ordinary && (i_idle_context ||
      (i_chunk_end && (i_saved_output || (i_response_output && i_success))));
  // 准备项的三种接收候选分别对应未到列末、列末保存字和列末成功响应。
  assign prepared_candidate[0] = prepared_enabled && i_idle_context && i_commit_context[0];
  assign prepared_candidate[1] = prepared_enabled && (i_idle_context || i_saved_output) &&
      (i_commit_context[0] || i_commit_context[1]);
  assign prepared_candidate[2] = prepared_enabled &&
      (i_idle_context || i_saved_output || i_response_output) && (|i_commit_context);
  assign prepared_ready = i_chunk_end ?
      (i_success ? prepared_candidate[2] : prepared_candidate[1]) : prepared_candidate[0];
  assign early_ready = p_register_descriptor && !i_prepared_valid && i_row_last &&
      i_early_output && i_chunk_end && !i_failure;
  assign commit_candidate = i_commit_context & {3{prepared_enabled}};

  //! 2. 在末级合并配置许可和快速上下文
  //! -----------------------------------

  assign reference_output = i_saved_output || (i_response_output && i_success);
  assign reference_commit = i_prepared_valid && !i_error && (i_commit_context[0] ||
      ((i_commit_context[1] || (i_commit_context[2] && i_success)) && i_chunk_end));
  assign reference_early = p_register_descriptor && !i_prepared_valid && i_row_last && i_early_output;
  assign reference_ready = i_static_ready && (i_idle_context || (reference_output && i_chunk_end) ||
      (reference_early && !i_failure && i_chunk_end && i_fast)) && !i_configure &&
      (ordinary || (reference_commit && i_fast));
  always_comb begin
    o_ready = reference_ready;
    o_commit = reference_commit;
    case (^{i_static_ready, i_idle_context, i_saved_output, i_response_output,
             i_early_output, i_row_last, i_chunk_end, i_prepared_valid, i_error,
             i_commit_context, i_fast, i_configure, i_success, i_failure})
      1'b0, 1'b1: begin
        o_ready = i_static_ready && !i_configure &&
            (ordinary_ready || (i_fast && (prepared_ready || early_ready)));
        o_commit = commit_candidate[0] ||
            (i_chunk_end && (commit_candidate[1] || (i_success && commit_candidate[2])));
      end
      default: begin end
    endcase
  end

endmodule

`default_nettype wire
