// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// 保存一个坐标准备请求，并在完整描述符与配置一致时提供结果。
module coordinate_prepare_transaction #(
  parameter int p_count_width = 32,
  parameter int p_slot_width = 32
) (
  input wire logic i_clk, // 工作时钟
  input wire logic i_rst_n, // 低有效异步复位
  input wire logic i_clear, // 配置切换或错误时清除准备请求
  input wire logic i_cancel, // 取消当前准备请求
  input wire logic i_hint_valid, // 提前位置候选有效
  output logic o_hint_ready, // 可以接收新的提前候选
  output logic o_hint_ready_early, // 不包含取消条件的提前接收资格
  output logic o_active, // 已保存一个候选
  output logic o_bound, // 已保存候选的完整字段
  output logic [31:0] o_active_p0, // 已保存候选的输出位置
  output logic [31:0] o_active_q0, // 已保存候选的通道位置
  input wire logic [31:0] i_hint_id, // 提前候选的标识
  input wire logic [31:0] i_hint_config, // 提前候选的配置标识
  input wire logic [31:0] i_hint_p0, // 提前候选的输出位置
  input wire logic [31:0] i_hint_q0, // 提前候选的通道位置
  input wire logic [15:0] i_output_width, // 配置中的输出宽度
  input wire logic [15:0] i_group_channels, // 配置中的通道组大小
  input wire logic [15:0] i_kernel_width, // 配置中的卷积核宽度
  input wire logic i_final_valid, // 完整候选描述符有效
  output logic o_final_ready, // 可以接收完整候选描述符
  input wire logic [31:0] i_final_id, // 完整候选的标识
  input wire logic [31:0] i_final_config, // 完整候选的配置标识
  input wire logic [191:0] i_final_fields, // 依次保存 p0、q0、行数、列数、组号和槽号
  input wire logic i_commit_valid, // 正式描述符被接收
  input wire logic [31:0] i_commit_id, // 正式描述符的标识
  input wire logic [31:0] i_commit_config, // 正式描述符的配置标识
  input wire logic [191:0] i_commit_fields, // 正式描述符的完整字段
  output logic o_hit, // 当前正式描述符可使用准备好的坐标
  output logic o_position_hit, // 当前正式描述符可使用输出位置
  output logic o_reduction_hit, // 当前正式描述符可使用通道和卷积核位置
  output logic [31:0] o_output_y, // 输出行坐标
  output logic [15:0] o_output_x, // 输出列坐标
  output logic [31:0] o_kernel_y, // 卷积核行坐标
  output logic [15:0] o_kernel_x, // 卷积核列坐标
  output logic [31:0] o_tap, // 卷积核位置的线性序号
  output logic [15:0] o_channel // 通道组内的位置
);
  logic active, bound;
  logic [31:0] id_q, config_q, p0_q, q0_q;
  logic [p_count_width-1:0] rows_q, columns_q;
  logic [31:0] group_index_q;
  logic [p_slot_width-1:0] slot_q;
  logic position_ready, reduction_ready, unused_position_busy, unused_reduction_busy;

  assign o_active = active;
  assign o_bound = bound;
  assign o_active_p0 = p0_q;
  assign o_active_q0 = q0_q;
  assign o_hint_ready_early = !active && !i_clear && !i_commit_valid;
  assign o_hint_ready = o_hint_ready_early && !i_cancel;
  assign o_final_ready = active && !bound && !i_clear && !i_cancel;
  wire identity_match = i_commit_valid && active && bound &&
      !i_clear && !i_cancel && i_commit_id == id_q && i_commit_config == config_q &&
      i_commit_fields[191:128] == {p0_q, q0_q} &&
      i_commit_fields[127:96] == 32'(rows_q) && i_commit_fields[95:64] == 32'(columns_q) &&
      i_commit_fields[63:32] == group_index_q && i_commit_fields[31:0] == 32'(slot_q);
  assign o_position_hit = identity_match && position_ready;
  assign o_reduction_hit = identity_match && reduction_ready;
  assign o_hit = o_position_hit && o_reduction_hit;

  // 本事务持有唯一候选直到结束，配置接收会清除事务，因此可复用保存的配置。
  parallel_position_prepare #(.p_key_width(1)) u_position (
    .i_clk(i_clk), .i_rst_n(i_rst_n), .i_clear(i_clear || i_cancel),
    .i_candidate_valid(active), .i_candidate_key(1'b0),
    .i_position(p0_q), .i_output_width(i_output_width), .o_ready(position_ready),
    .o_output_y(o_output_y), .o_output_x(o_output_x), .o_busy(unused_position_busy)
  );
  parallel_reduction_prepare #(.p_key_width(1)) u_reduction (
    .i_clk(i_clk), .i_rst_n(i_rst_n), .i_clear(i_clear || i_cancel),
    .i_candidate_valid(active), .i_candidate_key(1'b0),
    .i_reduction(q0_q), .i_group_channels(i_group_channels), .i_kernel_width(i_kernel_width),
    .o_ready(reduction_ready), .o_kernel_y(o_kernel_y), .o_kernel_x(o_kernel_x), .o_tap(o_tap),
    .o_channel(o_channel), .o_busy(unused_reduction_busy)
  );

  // 所有字段只有在正式描述符被接收时完全一致才允许使用准备结果。
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) begin
      active <= 1'b0; bound <= 1'b0;
      id_q <= '0; config_q <= '0; p0_q <= '0; q0_q <= '0;
      rows_q <= '0; columns_q <= '0; group_index_q <= '0; slot_q <= '0;
    end else if (i_clear || i_cancel) begin
      active <= 1'b0; bound <= 1'b0;
    end else if (i_hint_valid && o_hint_ready) begin
      active <= 1'b1; bound <= 1'b0;
      id_q <= i_hint_id; config_q <= i_hint_config; p0_q <= i_hint_p0; q0_q <= i_hint_q0;
    end else if (i_commit_valid && active && i_commit_id == id_q &&
                 i_commit_fields[191:160] == p0_q && i_commit_fields[159:128] == q0_q) begin
      active <= 1'b0; bound <= 1'b0;
    end else if (i_final_valid && o_final_ready) begin
      if (i_final_id == id_q && i_final_config == config_q &&
          i_final_fields[191:160] == p0_q && i_final_fields[159:128] == q0_q &&
          (i_final_fields[127:96] >> p_count_width) == 0 &&
          (i_final_fields[95:64] >> p_count_width) == 0 &&
          (i_final_fields[31:0] >> p_slot_width) == 0) begin
        rows_q <= i_final_fields[96+:p_count_width];
        columns_q <= i_final_fields[64+:p_count_width];
        group_index_q <= i_final_fields[63:32];
        slot_q <= i_final_fields[0+:p_slot_width];
        bound <= 1'b1;
      end
    end
  end
`ifdef NPU_SIM_ASSERT
  logic [47:0] accepted_configuration;
  always @(posedge i_clk) begin
    if (i_rst_n && i_hint_valid && o_hint_ready)
      accepted_configuration <= {i_output_width, i_group_channels, i_kernel_width};
    if (i_rst_n && active && !i_clear && !i_cancel)
      assert ({i_output_width, i_group_channels, i_kernel_width} == accepted_configuration);
  end
`endif
endmodule

`default_nettype wire
