// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// =============================================================================
// 模块名：conv_stream_chunk_end
// 功能描述：
//   并行检查各输出通道的列边界与缓存字数据覆盖资格，按通道分组归并判断本次
//   输出拍是否到达当前分块行末（o_end）。
// 优化说明：
//   1. 将 !i_column_lane[0] 折叠进第 0 通道的边界与字覆盖许可信号（各自仍保持
//      5 输入以内，单级 LUT5 完成），消除末级额外的 LUT2，使 16 通道归并由
//      4 级 LUT 压缩至 3 级 LUT；
//   2. 综合模式下移除多余的 keep_hierarchy 屏障，允许综合器对高扇出 o_end 做
//      跨边界逻辑合并与局部复制，直接缓解 stream -> runtime_registers 关键路径。
// =============================================================================
module conv_stream_chunk_end #(
  parameter int p_lanes        = 8, // 每拍输出通道并行数
  parameter int p_narrow_lanes = 8  // 窄输出模式下的每拍通道数上限
) (
  input  wire logic [p_lanes:0]   i_column_lane,   // 当前及下一通道位于分块列范围内
  input  wire logic [p_lanes-1:0] i_group_lane,    // 各通道位于当前通道组范围内
  input  wire logic [p_lanes-1:0] i_active_lane,   // 各通道位于有效归约范围内
  input  wire logic [p_lanes-1:0] i_word_s8,       // 八位格式下缓存字能够覆盖的通道
  input  wire logic [p_lanes-1:0] i_word_s16,      // 十六位格式下缓存字能够覆盖的通道
  input  wire logic               i_narrow_output, // 当前输出受总线通道数限制
  input  wire logic               i_past_active,   // 当前输出已经越过有效归约区域
  input  wire logic               i_word_output,   // 当前输出使用缓存数据字
  input  wire logic               i_input_s16,     // 输入样本使用十六位格式
  output logic               o_end            // 本次输出到达分块行末
);

  localparam int p_groups = (p_lanes + 2) / 3;

  logic [p_lanes-1:0]  static_end;
  logic [p_lanes-1:0]  static_end_eff;
  logic [p_lanes-1:0]  selected_word;
  logic [p_lanes-1:0]  selected_word_eff;
  logic [p_groups-1:0] group_end;
  logic                parallel_end;

  for (genvar lane = 0; lane < p_lanes; lane++) begin : g_lane
    // 每条通道独立完成完整范围资格，输出格式不进入该比较。
    conv_im2col_chunk_lane #(.p_narrow_lane(lane < p_narrow_lanes)) u_boundary (
      .i_narrow_output       (i_narrow_output),
      .i_column_allowed      (i_column_lane[lane]),
      .i_next_column_allowed (i_column_lane[lane + 1]),
      .i_past_active         (i_past_active),
      .i_group_allowed       (i_group_lane[lane]),
      .i_active_allowed      (i_active_lane[lane]),
      .o_end                 (static_end[lane])
    );

    assign selected_word[lane] = !i_word_output ||
        (i_input_s16 ? i_word_s16[lane] : i_word_s8[lane]);

    if (lane == 0) begin : g_fold_col0
      // 将 !i_column_lane[0] 并行折叠进第 0 通道：当首列已越界时同时置位有效掩码与字许可，
      // 既保持单级 LUT5，又省去末级 |group_end 之后的额外 LUT2。
      assign static_end_eff[0]    = !i_column_lane[0] || static_end[0];
      assign selected_word_eff[0] = !i_column_lane[0] || selected_word[0];
    end else begin : g_pass_lane
      assign static_end_eff[lane]    = static_end[lane];
      assign selected_word_eff[lane] = selected_word[lane];
    end
  end

  // 每 3 个通道由单级 LUT6 完成乘积累加归并，末级由单级 LUT6 直接或归并全部组结果。
  for (genvar group_index = 0; group_index < p_groups; group_index++) begin : g_group
    localparam int p_first = group_index * 3;
    localparam int p_count = (p_lanes - p_first < 3) ? (p_lanes - p_first) : 3;
    assign group_end[group_index] = |(static_end_eff[p_first +: p_count] &
                                      selected_word_eff[p_first +: p_count]);
  end

  assign parallel_end = |group_end;

`ifdef SYNTHESIS
  assign o_end = parallel_end;
`else
  logic [2:0] reference_format;
  logic       reference_end;

  assign reference_format = {|static_end, |(static_end & i_word_s16), |(static_end & i_word_s8)};
  conv_im2col_chunk_end_select u_unknown (
    .i_first_column_allowed (i_column_lane[0]),
    .i_word_output          (i_word_output),
    .i_input_s16            (i_input_s16),
    .i_format_end           (reference_format),
    .o_end                  (reference_end)
  );

  // 未知输入保留三种输出格式的逐位传播。
  always_comb begin
    o_end = reference_end;
    case (^{i_column_lane, i_group_lane, i_active_lane, i_word_s8, i_word_s16,
             i_narrow_output, i_past_active, i_word_output, i_input_s16})
      1'b0, 1'b1: o_end = parallel_end;
      default: ;
    endcase
  end
`endif

endmodule

`default_nettype wire
