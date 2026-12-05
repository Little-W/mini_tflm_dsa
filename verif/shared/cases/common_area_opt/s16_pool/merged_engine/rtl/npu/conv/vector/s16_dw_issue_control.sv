`timescale 1ns/1ps
`default_nettype none
// 依据深度卷积状态和后级就绪情况，确认操作数发射与快照接收。
module s16_dw_issue_control (
  input wire logic i_s16_active, // 当前任务为十六位深度卷积。
  input wire logic i_issue_candidate, // 原状态机与输入存储允许发射当前组。
  input wire logic i_issue_ready, // 十六位累加器能够接收当前组。
  input wire logic i_initialized, // 当前像素的完整偏置已经装入累加器。
  input wire logic i_execute, // 当前处于深度卷积计算状态。
  input wire logic i_tap_in_bounds, // 当前窗口位置位于输入范围内。
  input wire logic i_group_last, // 当前组是本窗口位置的最后一组。
  input wire logic i_finish, // 原状态机已经完成当前像素的全部组。
  input wire logic i_snapshot_pending, // 上一快照尚未从后级释放。
  input wire logic i_snapshot_valid, // 当前累加快照已有效。
  input wire logic i_backend_ready, // 后级能够接收当前快照。
  input wire logic i_accum_error, // 当前快照或先前计算出现累加溢出。
  output logic o_issue_fire, // 当前通道组在此边沿被接收。
  output logic o_tap_advance, // 当前窗口位置已经完成，可以推进。
  output logic o_snapshot_fire // 当前像素快照在此边沿被接收。
);
  assign o_issue_fire=i_issue_candidate && (!i_s16_active || (i_initialized && i_issue_ready));
  assign o_tap_advance=i_execute && (!i_s16_active || i_initialized) &&
      (!i_tap_in_bounds || (o_issue_fire && i_group_last));
  assign o_snapshot_fire=i_finish && !i_snapshot_pending &&
      (!i_s16_active || (i_initialized && i_snapshot_valid && i_backend_ready && !i_accum_error));
endmodule
`default_nettype wire
