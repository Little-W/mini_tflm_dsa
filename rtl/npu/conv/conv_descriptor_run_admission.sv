// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 使用共用的运行阶段候选形成描述符接收与提交资格。
// 保存字和响应阶段直接共用完成条件，下游接收能力仅参与末级许可。
(* keep_hierarchy = "yes" *)
module conv_descriptor_run_admission #(
  parameter bit p_register_descriptor = 1'b1
) (
  input  wire logic i_static_ready,    // 配置和准备阶段允许接收描述符
  input  wire logic i_idle_context,    // 原始状态处于空闲阶段
  input  wire logic i_saved_output,    // 保存字或填充阶段满足末行条件
  input  wire logic i_response_output, // 缓存响应阶段满足末行条件
  input  wire logic i_early_output,    // 当前运行项处于可以提前准备的输出阶段
  input  wire logic i_check,           // 原始状态正在检查已提交的描述符
  input  wire logic i_write_ready,     // 下游允许接收当前输出
  input  wire logic i_row_last,        // 当前输出行为描述符最后一行
  input  wire logic i_chunk_end,       // 当前输出完成描述符最后一列
  input  wire logic i_prepared_valid,  // 准备槽保存有效描述符
  input  wire logic i_error,           // 当前任务存在错误并禁止提交
  input  wire logic i_fast,            // 输入描述符可以复用已保存的坐标
  input  wire logic i_configure,       // 当前周期接收新的卷积配置
  input  wire logic i_success,         // 当前缓存响应成功
  input  wire logic i_failure,         // 当前缓存响应报告错误
  output logic o_ready,          // 当前周期可接收一个描述符
  output logic o_commit          // 当前周期可提交准备槽中的描述符
);
  logic ordinary, prepared_enabled, idle_commit;
  (* keep = "true" *) logic output_context;
  (* keep = "true" *) logic ordinary_ready, prepared_ready, early_ready;
  logic reference_idle_commit, reference_commit, reference_early, reference_ready;

  // 空闲提交和输出完成各自形成候选，末级共用下游接收条件。
  assign ordinary = !p_register_descriptor || !i_prepared_valid;
  assign prepared_enabled = i_prepared_valid && !i_error;
  assign idle_commit = !i_check && i_idle_context;
  assign output_context = i_saved_output || (i_response_output && i_success);
  conv_descriptor_output_accept u_ordinary (
    .i_enabled(ordinary), .i_idle(i_idle_context), .i_write_ready(i_write_ready),
    .i_chunk_end(i_chunk_end), .i_output(output_context), .o_accept(ordinary_ready)
  );
  conv_descriptor_output_accept u_prepared (
    .i_enabled(prepared_enabled), .i_idle(idle_commit), .i_write_ready(i_write_ready),
    .i_chunk_end(i_chunk_end), .i_output(output_context), .o_accept(prepared_ready)
  );
  assign early_ready = p_register_descriptor && !i_prepared_valid && i_row_last &&
      i_early_output && i_chunk_end && !i_failure;

  // 完整条件保留状态检查和输入未知值的逐项传播。
  always_comb begin
    reference_idle_commit = i_idle_context;
    if (i_check) reference_idle_commit = 1'b0;
  end
  assign reference_commit = prepared_enabled &&
      (reference_idle_commit || (i_write_ready && i_chunk_end && output_context));
  assign reference_early = p_register_descriptor && !i_prepared_valid && i_row_last && i_early_output;
  assign reference_ready = i_static_ready &&
      (i_idle_context || (i_write_ready && i_chunk_end && output_context) ||
       (reference_early && !i_failure && i_chunk_end && i_fast)) && !i_configure &&
      (ordinary || (reference_commit && i_fast));
  always_comb begin
    o_ready = reference_ready;
    o_commit = reference_commit;
    case (^{i_static_ready, i_idle_context, i_saved_output, i_response_output,
             i_early_output, i_check, i_write_ready, i_row_last, i_chunk_end,
             i_prepared_valid, i_error, i_fast, i_configure, i_success, i_failure})
      1'b0, 1'b1: begin
        o_ready = i_static_ready && !i_configure &&
            (ordinary_ready || (i_fast && (prepared_ready || early_ready)));
        o_commit = prepared_ready;
      end
      default: begin end
    endcase
  end
endmodule

`default_nettype wire
