// SPDX-License-Identifier: Apache-2.0
`timescale 1ns/1ps
`default_nettype none
// 依据深度卷积状态和后级就绪情况，确认操作数发射与快照接收。
module s16_dw_issue_control (
  input wire logic i_s16_active, i_issue_candidate, i_issue_ready, i_initialized,
  input wire logic i_execute, i_tap_in_bounds, i_group_last, i_finish,
  input wire logic i_snapshot_pending, i_snapshot_valid, i_backend_ready, i_accum_error,
  output logic o_issue_fire, o_tap_advance, o_snapshot_fire
);
  assign o_issue_fire=i_issue_candidate && (!i_s16_active || (i_initialized && i_issue_ready));
  assign o_tap_advance=i_execute && (!i_s16_active || i_initialized) &&
      (!i_tap_in_bounds || (o_issue_fire && i_group_last));
  assign o_snapshot_fire=i_finish && !i_snapshot_pending &&
      (!i_s16_active || (i_initialized && i_snapshot_valid && i_backend_ready && !i_accum_error));
endmodule
`default_nettype wire
