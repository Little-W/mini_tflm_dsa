// SPDX-License-Identifier: Apache-2.0
`default_nettype none

// Consolidated single-caller domain helper modules (14 modules).

// --- conv_kernel_step_equal.sv ---
// 检查核列与有符号短步长的模加结果是否等于卷积核末列。
module conv_kernel_step_equal (
  input wire logic [15:0] i_base,
  input wire logic signed [2:0] i_step,
  input wire logic [15:0] i_last,
  output logic o_equal
);
  assign o_equal = (i_base + 16'($signed(i_step))) == i_last;
endmodule

// --- conv_descriptor_word_status.sv ---
// 在描述符提交边沿保存首个数据字的复用资格和填充状态。
// 当前响应先更新运行字的比较来源，检查周期直接使用已保存的一位结果。
module conv_descriptor_word_status #(
  parameter int p_tag_width = 29
) (
  input wire logic i_clk, // 描述符状态寄存器时钟
  input wire logic i_write, // 本周期提交有效的快速描述符
  input wire logic [p_tag_width-1:0] i_target_tag, // 准备项实际首地址的数据字标签
  input wire logic [p_tag_width-1:0] i_saved_tag, // 准备项随身保存的数据字标签
  input wire logic i_saved_valid, // 准备项保存的数据字有效
  input wire logic [p_tag_width-1:0] i_live_tag, // 当前运行数据字的标签
  input wire logic i_live_valid, // 当前运行数据字有效
  input wire logic [p_tag_width-1:0] i_response_tag, // 本周期接收响应对应的数据字标签
  input wire logic i_response_valid, // 本周期响应将写入运行数据字
  input wire logic i_padding, // 准备项首个输入位置需要填充
  output logic o_saved_hit, // 首地址命中随描述符保存的数据字
  output logic o_live_hit, // 首地址命中检查周期可见的运行数据字
  output logic o_padding // 检查周期的填充状态
);
  logic [p_tag_width-1:0] next_live_tag;
  logic next_live_valid;
  logic saved_equal, live_equal, saved_hit;

  // 提交与当前响应接收同周期时，下一周期的数据字来自本次响应。
  always_comb begin
    next_live_tag = i_live_tag;
    next_live_valid = i_live_valid;
    if (i_response_valid) begin
      next_live_tag = i_response_tag;
      next_live_valid = 1'b1;
    end
  end
  conv_descriptor_match #(.p_width(p_tag_width), .p_preserve_groups(1'b1)) u_saved_match (
    .i_a(i_target_tag), .i_b(i_saved_tag), .o_equal(saved_equal)
  );
  conv_descriptor_match #(.p_width(p_tag_width), .p_preserve_groups(1'b1)) u_live_match (
    .i_a(i_target_tag), .i_b(next_live_tag), .o_equal(live_equal)
  );
  assign saved_hit = i_saved_valid && saved_equal;
  always_ff @(posedge i_clk) begin
    if (i_write) begin
      o_saved_hit <= saved_hit;
      // 保存字在检查周期优先成为运行字，两项资格使用同一数据来源。
      o_live_hit <= saved_hit || (next_live_valid && live_equal);
      o_padding <= i_padding;
    end
  end
endmodule

// --- conv_descriptor_window_target.sv ---
module conv_descriptor_window_target (
  input wire logic i_clk,
  input wire logic i_write,
  input wire logic [31:0] i_preparing_reduction,
  input wire logic [31:0] i_saved_reduction,
  input wire logic [32:0] i_step,
  input wire logic [31:0] i_target,
  output logic o_equal
);
  logic [32:0] target_sum, target_q;
  logic unused_saved_reduction;
  assign unused_saved_reduction = ^i_saved_reduction;
  assign target_sum = {1'b0, i_preparing_reduction} + i_step;
  always_ff @(posedge i_clk) begin
    if (i_write) target_q <= target_sum;
  end
  assign o_equal = (target_q == {1'b0, i_target});
endmodule

// --- conv_descriptor_address_add.sv ---
// =============================================================================
// 模块名：conv_descriptor_address_add
// 功能描述：
//   计算描述符提交阶段的完整定宽字节地址和值，采用纯行为级 SystemVerilog 写法，
//   在保持完整模加与四态传播语义的同时消除冗余并行前缀树开销。
// =============================================================================
module conv_descriptor_address_add #(
  parameter int p_width = 32 // 地址加法位宽
) (
  input  wire logic [p_width-1:0] i_a,     // 已保存的地址基值
  input  wire logic [p_width-1:0] i_b,     // 本次提交的地址增量
  input  wire logic               i_carry, // 最低位输入进位
  output logic [p_width-1:0] o_sum    // 提交阶段的完整定宽地址
);

  logic unused_carry;
  assign {unused_carry, o_sum} = {1'b0, i_a} + {1'b0, i_b} + {{p_width{1'b0}}, i_carry};

endmodule

// --- conv_im2col_descriptor_state.sv ---
// 描述符范围、填充和字命中各自完成后，独立选择下一运行状态。
module conv_im2col_descriptor_state #(
  parameter bit p_register_descriptor = 1'b0
) (
  input wire logic i_invalid, // 描述符参数超出有效范围。
  input wire logic i_fast, // 描述符具有已准备的快速路径数据。
  input wire logic i_padding, // 描述符首个输出位置为填充。
  input wire logic i_word_hit, // 描述符命中已保存或返回的缓存字。
  input wire logic i_cache_req_ready, // 缓存请求能够被接收。
  output conv_im2col_frontend_pkg::st_t o_state // 描述符接收后的运行状态。
);
  import conv_im2col_frontend_pkg::*;

  always_comb begin
    o_state = IDLE;
    if (i_invalid) begin
      o_state = IDLE;
    end else if (i_fast) begin
      if (p_register_descriptor) o_state = DESCRIPTOR_CHECK;
      else if (i_padding) o_state = ZERO_STREAM;
      else if (i_word_hit) o_state = STREAM;
      else o_state = i_cache_req_ready ? WAIT_WORD : FETCH;
    end else if (p_register_descriptor) o_state = P_HISTORY;
    else o_state = P_DECODE;
  end
endmodule

// --- conv_descriptor_add.sv ---
// =============================================================================
// 模块名：conv_descriptor_add
// 功能描述：
//   计算描述符提交阶段的定宽带进位模加法结果，采用纯行为级 SystemVerilog 写法
//   让综合工具直接映射到高效进位链，避免手工分组前缀树带来的多余 LUT 消耗。
// =============================================================================
module conv_descriptor_add #(
  parameter int p_width = 35 // 加法器位宽
) (
  input  wire logic [p_width-1:0] i_a,     // 第一个定宽操作数
  input  wire logic [p_width-1:0] i_b,     // 第二个定宽操作数
  input  wire logic               i_carry, // 最低位输入进位
  output logic [p_width-1:0] o_sum    // 保留完整位宽的模加法结果
);

  logic unused_carry;
  assign {unused_carry, o_sum} = {1'b0, i_a} + {1'b0, i_b} + {{p_width{1'b0}}, i_carry};

endmodule

// --- conv_descriptor_bounds.sv ---
// 检查描述符空间、归约和通道组范围。
module conv_descriptor_bounds #(
  parameter int p_rw = 5,
  parameter int p_tile_count_w = 5,
  parameter bit p_register_descriptor = 1'b1,
  localparam int p_row_low_w = p_rw < 32 ? p_rw : 31,
  localparam int p_row_high_w = 32 - p_row_low_w
) (
  input wire logic [31:0] i_tile_p0,
  input wire logic [31:0] i_tile_q0,
  input wire logic [p_rw-1:0] i_tile_rows,
  input wire logic [31:0] i_reduction_len,
  input wire logic [31:0] i_position_count,
  input wire logic [p_row_high_w-1:0] i_position_high_minus_one_q,
  input wire logic [15:0] i_channel,
  input wire logic [31:0] i_channel_extended,
  input wire logic [15:0] i_group,
  input wire logic [p_tile_count_w-1:0] i_columns,
  input wire logic [2:0] i_high_relation,
  output logic o_tile_rows_in_range,
  output logic o_tile_q_before_end,
  output logic o_group_fits
);
  conv_descriptor_extent #(.p_rw(p_rw)) u_extent (
    .i_tile_p0(i_tile_p0), .i_tile_q0(i_tile_q0), .i_tile_rows(i_tile_rows),
    .i_reduction_len(i_reduction_len), .i_position_count(i_position_count),
    .i_position_high_minus_one_q(i_position_high_minus_one_q),
    .o_tile_rows_in_range(o_tile_rows_in_range), .o_tile_q_before_end(o_tile_q_before_end)
  );
  if (p_tile_count_w < 16) begin : g_incoming_group_range
    conv_descriptor_group_fits #(
      .p_low_width(p_tile_count_w), .p_saved_high(p_register_descriptor && p_rw <= p_tile_count_w)
    ) u_fits (
      .i_channel(i_channel), .i_group(i_group), .i_columns(i_columns),
      .i_high_relation(i_high_relation), .o_fits(o_group_fits)
    );
  end else begin : g_incoming_group_range_wide
    assign o_group_fits = 32'(i_columns) <= 32'(i_group) - i_channel_extended;
  end
endmodule

// --- conv_descriptor_extent.sv ---
// 描述符归约起点和空间终点的完整范围检查。
module conv_descriptor_extent #(
  parameter int unsigned p_rw = 5,
  localparam int p_row_low_w = p_rw < 32 ? p_rw : 31,
  localparam int p_row_high_w = 32 - p_row_low_w
) (
  input  wire logic [31:0] i_tile_p0,
  input  wire logic [31:0] i_tile_q0,
  input  wire logic [p_rw-1:0] i_tile_rows,
  input  wire logic [31:0] i_reduction_len,
  input  wire logic [31:0] i_position_count,
  input  wire logic [p_row_high_w-1:0] i_position_high_minus_one_q,
  output logic o_tile_rows_in_range,
  output logic o_tile_q_before_end
);
  logic unused_pos_high_m1;
  assign unused_pos_high_m1 = ^i_position_high_minus_one_q;
  assign o_tile_q_before_end = i_tile_q0 < i_reduction_len;
  assign o_tile_rows_in_range = ({1'b0, i_tile_p0} + {1'b0, 32'(i_tile_rows)}) <= {1'b0, i_position_count};
endmodule

// --- conv_descriptor_word_span.sv ---
module conv_descriptor_word_span #(
  parameter int p_word_shift = 3
) (
  input wire logic [p_word_shift-1:0] i_offset,
  input wire logic [31:0] i_bytes,
  output logic o_inside
);
  localparam int p_word_bytes = 1 << p_word_shift;
  logic [31:0] span_sum;
  assign span_sum = 32'(i_offset) + i_bytes;
  assign o_inside = (span_sum <= 32'(p_word_bytes));
endmodule

// --- conv_descriptor_qualify.sv ---
// 合并描述符候选的资格条件，并按参数处理优先窗口的占用关系。
module conv_descriptor_qualify #(
  parameter int unsigned p_flags = 6,
  parameter logic [p_flags-1:0] p_expected = '1,
  parameter bit p_window_priority = 1'b0
) (
  input wire logic [p_flags-1:0] i_flags, // 当前候选的独立资格条件
  input wire logic [1:0] i_window, // 优先窗口的上下文及匹配条件
  output logic o_valid // 当前候选通过全部资格检查
);
  assign o_valid = (&(i_flags ~^ p_expected)) && (!p_window_priority || !(i_window[1] && i_window[0]));
endmodule

// --- conv_descriptor_padding_select.sv ---
// 模块作用：并行准备普通核位置和空间窗口的填充结果，下一分块资格只控制末级选择。
module conv_descriptor_padding_select (
  input wire logic i_window_context, // 已保存空间窗口适用于输入描述符
  input wire logic [3:0] i_position, // 前一行、后退核列、前进核列和相同核位置的匹配结果
  input wire logic i_next_tile, // 输入描述符采用下一空间分块的首位置
  input wire logic i_skip_tap, // 输入描述符跳过一个卷积核位置
  input wire logic i_same_q, // 输入描述符保持当前归约起点
  input wire logic i_tap_wrap, // 卷积核列推进时需要换行
  input wire logic [8:0] i_padding, // 原位置、前进、换行、跳步、下一分块和四种窗口的填充结果
  output logic o_padding // 当前描述符首位置的填充结果
);
  logic ordinary_padding;
  logic window_padding;
  logic window_selected;

  assign ordinary_padding = i_skip_tap ? i_padding[3] : i_same_q ?
      i_padding[0] : i_tap_wrap ? i_padding[2] : i_padding[1];
  assign window_padding = i_position[0] ? i_padding[5] : i_position[3] ?
      i_padding[8] : i_position[1] ? i_padding[6] : i_padding[7];
  assign window_selected = i_window_context && (|i_position);
  assign o_padding = window_selected ? window_padding :
      i_next_tile ? i_padding[4] : ordinary_padding;
endmodule

// --- conv_descriptor_group_steps.sv ---
module conv_descriptor_group_steps (
  input wire logic [31:0] i_reduction,
  input wire logic [15:0] i_group_channels,
  output logic [32:0] o_next_group,
  output logic [32:0] o_skip_group
);
  assign o_next_group = {1'b0, i_reduction} + {17'd0, i_group_channels};
  assign o_skip_group = {1'b0, i_reduction} + {16'd0, i_group_channels, 1'b0};
endmodule

// --- conv_descriptor_static_ready.sv ---
// 配置准备与后台操作分别检查六个状态位，再合并描述符接收的静态许可。
module conv_descriptor_static_ready (
  input wire logic [2:0] i_config_phase, // 配置参数计算阶段
  input wire logic [1:0] i_address_phase, // 地址步长准备阶段
  input wire logic i_configured, // 当前卷积配置已经保存
  input wire logic i_error, // 当前任务存在错误
  input wire logic [4:0] i_pending, // 预测计算、预测配置及缓存配置的五项等待状态
  output logic o_ready // 当前配置允许接收描述符
);
  logic [1:0] group_ready;
  assign group_ready[0] = !(|{i_config_phase, i_address_phase, !i_configured});
  assign group_ready[1] = !(|{i_error, i_pending});
  assign o_ready = &group_ready;
endmodule

// --- conv_descriptor_group_fits.sv ---
// 检查分块通道列范围是否满足组内余量条件。
module conv_descriptor_group_fits #(
  parameter int unsigned p_low_width = 5,
  parameter bit p_saved_high = 1'b1,
  localparam int unsigned p_high_width = 16 - p_low_width
) (
  input  wire logic [15:0] i_channel,
  input  wire logic [15:0] i_group,
  input  wire logic [p_low_width-1:0] i_columns,
  input  wire logic [2:0] i_high_relation,
  output logic o_fits
);
  logic unused_inputs;
  assign unused_inputs = ^{p_saved_high, i_high_relation};
  logic [16:0] channel_end;
  assign channel_end = {1'b0, i_channel} + 17'(i_columns);
  assign o_fits = (i_group < i_channel) || (channel_end <= {1'b0, i_group});
endmodule

`default_nettype wire
