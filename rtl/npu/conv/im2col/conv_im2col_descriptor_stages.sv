`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/descriptor/conv_im2col_descriptor_helpers.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// Consolidated single-caller domain helper modules (14 modules).

// --- conv_kernel_step_equal.sv ---
// 检查核列与有符号短步长的模加结果是否等于卷积核末列。
module conv_kernel_step_equal (
  input wire [15:0] i_base,
  input wire signed [2:0] i_step,
  input wire [15:0] i_last,
  output wire o_equal
);
  assign o_equal = (i_base + 16'($signed(i_step))) == i_last;
endmodule

// --- conv_descriptor_word_status.sv ---
// 在描述符提交边沿保存首个数据字的复用资格和填充状态。
// 当前响应先更新运行字的比较来源，检查周期直接使用已保存的一位结果。
module conv_descriptor_word_status #(
  parameter int p_tag_width = 29
) (
  input wire i_clk, // 描述符状态寄存器时钟
  input wire i_write, // 本周期提交有效的快速描述符
  input wire [p_tag_width-1:0] i_target_tag, // 准备项实际首地址的数据字标签
  input wire [p_tag_width-1:0] i_saved_tag, // 准备项随身保存的数据字标签
  input wire i_saved_valid, // 准备项保存的数据字有效
  input wire [p_tag_width-1:0] i_live_tag, // 当前运行数据字的标签
  input wire i_live_valid, // 当前运行数据字有效
  input wire [p_tag_width-1:0] i_response_tag, // 本周期接收响应对应的数据字标签
  input wire i_response_valid, // 本周期响应将写入运行数据字
  input wire i_padding, // 准备项首个输入位置需要填充
  output wire o_saved_hit, // 首地址命中随描述符保存的数据字
  output wire o_live_hit, // 首地址命中检查周期可见的运行数据字
  output wire o_padding // 检查周期的填充状态
);

  logic o_live_hit_int;
  logic o_padding_int;
  logic o_saved_hit_int;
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
      o_saved_hit_int <= saved_hit;
      // 保存字在检查周期优先成为运行字，两项资格使用同一数据来源。
      o_live_hit_int <= saved_hit || (next_live_valid && live_equal);
      o_padding_int <= i_padding;
    end
  end

  assign o_live_hit = o_live_hit_int;
  assign o_padding = o_padding_int;
  assign o_saved_hit = o_saved_hit_int;
endmodule

// --- conv_descriptor_window_target.sv ---
module conv_descriptor_window_target (
  input wire i_clk,
  input wire i_write,
  input wire [31:0] i_preparing_reduction,
  input wire [31:0] i_saved_reduction,
  input wire [32:0] i_step,
  input wire [31:0] i_target,
  output wire o_equal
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
  input wire [p_width-1:0] i_a,     // 已保存的地址基值
  input wire [p_width-1:0] i_b,     // 本次提交的地址增量
  input wire i_carry, // 最低位输入进位
  output wire [p_width-1:0] o_sum    // 提交阶段的完整定宽地址
);

  logic unused_carry;
  assign {unused_carry, o_sum} = {1'b0, i_a} + {1'b0, i_b} + {{p_width{1'b0}}, i_carry};

endmodule

// --- conv_im2col_descriptor_state.sv ---
// 描述符范围、填充和字命中各自完成后，独立选择下一运行状态。
module conv_im2col_descriptor_state #(
  parameter bit p_register_descriptor = 1'b0
) (
  input wire i_invalid, // 描述符参数超出有效范围。
  input wire i_fast, // 描述符具有已准备的快速路径数据。
  input wire i_padding, // 描述符首个输出位置为填充。
  input wire i_word_hit, // 描述符命中已保存或返回的缓存字。
  input wire i_cache_req_ready, // 缓存请求能够被接收。
  output wire conv_im2col_frontend_pkg::st_t o_state // 描述符接收后的运行状态。
);
  import conv_im2col_frontend_pkg::*;


  conv_im2col_frontend_pkg::st_t o_state_int;
  always_comb begin
    o_state_int = IDLE;
    if (i_invalid) begin
      o_state_int = IDLE;
    end else if (i_fast) begin
      if (p_register_descriptor) o_state_int = DESCRIPTOR_CHECK;
      else if (i_padding) o_state_int = ZERO_STREAM;
      else if (i_word_hit) o_state_int = STREAM;
      else o_state_int = i_cache_req_ready ? WAIT_WORD : FETCH;
    end else if (p_register_descriptor) o_state_int = P_HISTORY;
    else o_state_int = P_DECODE;
  end

  assign o_state = o_state_int;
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
  input wire [p_width-1:0] i_a,     // 第一个定宽操作数
  input wire [p_width-1:0] i_b,     // 第二个定宽操作数
  input wire i_carry, // 最低位输入进位
  output wire [p_width-1:0] o_sum    // 保留完整位宽的模加法结果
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
  input wire [31:0] i_tile_p0,
  input wire [31:0] i_tile_q0,
  input wire [p_rw-1:0] i_tile_rows,
  input wire [31:0] i_reduction_len,
  input wire [31:0] i_position_count,
  input wire [p_row_high_w-1:0] i_position_high_minus_one_q,
  input wire [15:0] i_channel,
  input wire [31:0] i_channel_extended,
  input wire [15:0] i_group,
  input wire [p_tile_count_w-1:0] i_columns,
  input wire [2:0] i_high_relation,
  output wire o_tile_rows_in_range,
  output wire o_tile_q_before_end,
  output wire o_group_fits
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
  input wire [31:0] i_tile_p0,
  input wire [31:0] i_tile_q0,
  input wire [p_rw-1:0] i_tile_rows,
  input wire [31:0] i_reduction_len,
  input wire [31:0] i_position_count,
  input wire [p_row_high_w-1:0] i_position_high_minus_one_q,
  output wire o_tile_rows_in_range,
  output wire o_tile_q_before_end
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
  input wire [p_word_shift-1:0] i_offset,
  input wire [31:0] i_bytes,
  output wire o_inside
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
  input wire [p_flags-1:0] i_flags, // 当前候选的独立资格条件
  input wire [1:0] i_window, // 优先窗口的上下文及匹配条件
  output wire o_valid // 当前候选通过全部资格检查
);
  assign o_valid = (&(i_flags ~^ p_expected)) && (!p_window_priority || !(i_window[1] && i_window[0]));
endmodule

// --- conv_descriptor_padding_select.sv ---
// 模块作用：并行准备普通核位置和空间窗口的填充结果，下一分块资格只控制末级选择。
module conv_descriptor_padding_select (
  input wire i_window_context, // 已保存空间窗口适用于输入描述符
  input wire [3:0] i_position, // 前一行、后退核列、前进核列和相同核位置的匹配结果
  input wire i_next_tile, // 输入描述符采用下一空间分块的首位置
  input wire i_skip_tap, // 输入描述符跳过一个卷积核位置
  input wire i_same_q, // 输入描述符保持当前归约起点
  input wire i_tap_wrap, // 卷积核列推进时需要换行
  input wire [8:0] i_padding, // 原位置、前进、换行、跳步、下一分块和四种窗口的填充结果
  output wire o_padding // 当前描述符首位置的填充结果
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
  input wire [31:0] i_reduction,
  input wire [15:0] i_group_channels,
  output wire [32:0] o_next_group,
  output wire [32:0] o_skip_group
);
  assign o_next_group = {1'b0, i_reduction} + {17'd0, i_group_channels};
  assign o_skip_group = {1'b0, i_reduction} + {16'd0, i_group_channels, 1'b0};
endmodule

// --- conv_descriptor_static_ready.sv ---
// 配置准备与后台操作分别检查六个状态位，再合并描述符接收的静态许可。
module conv_descriptor_static_ready (
  input wire [2:0] i_config_phase, // 配置参数计算阶段
  input wire [1:0] i_address_phase, // 地址步长准备阶段
  input wire i_configured, // 当前卷积配置已经保存
  input wire i_error, // 当前任务存在错误
  input wire [4:0] i_pending, // 预测计算、预测配置及缓存配置的五项等待状态
  output wire o_ready // 当前配置允许接收描述符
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
  input wire [15:0] i_channel,
  input wire [15:0] i_group,
  input wire [p_low_width-1:0] i_columns,
  input wire [2:0] i_high_relation,
  output wire o_fits
);
  logic unused_inputs;
  assign unused_inputs = ^{p_saved_high, i_high_relation};
  logic [16:0] channel_end;
  assign channel_end = {1'b0, i_channel} + 17'(i_columns);
  assign o_fits = (i_group < i_channel) || (channel_end <= {1'b0, i_group});
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/descriptor/address/conv_descriptor_read_state.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// =============================================================================
// 模块名：conv_descriptor_read_state
// 功能描述：
//   保存准备描述符的首字读取归属、数据字标签和单拍范围；在请求写入边沿保存
//   捕获标签与准备项标签的分组相等结果，后续合并各组结果以取消重复缓存读取。
// 优化说明：
//   将标签分组比较位宽 TAG_GROUP_WIDTH 由 4 调整为 3（每组 6 输入），使单组
//   相等比较严格映射为单级 LUT6（消除原 LUT6+LUT3 两级串联），直接压缩
//   Vivado 150 MHz 下 compare_tag_equal_group_q_reg/D 关键路径深度。
// =============================================================================
module conv_descriptor_read_state #(
  parameter int p_word_shift   = 3,   // 缓存读字宽度对应的字节右移位数
  parameter int p_lanes        = 8,   // 每拍输出通道并行数
  parameter int p_narrow_lanes = 4,   // 窄输出模式下的每拍通道数上限
  parameter bit p_enabled      = 1'b1 // 是否启用同字重复请求取消功能
) (
  input wire i_clk,                // 状态寄存器时钟
  input wire i_rst_n,              // 低有效异步复位
  input wire i_configure,          // 接收新卷积配置并清除读取状态
  input wire i_error,              // 当前任务错误并清除读取状态
  input wire i_accept,             // 接收新的准备描述符
  input wire i_commit,             // 准备描述符转入运行项
  input wire i_read_fire,          // 新描述符的首字候选进入请求寄存器
  input wire i_read_candidate,     // 忽略快速路径和缓存字命中时的首字读取资格
  input wire i_response_consumed,  // 当前运行项已经消费缓存响应
  input wire i_prepared_valid,     // 当前存在尚未提交的准备描述符
  input wire i_request_write,      // 请求寄存器本周期保存新候选
  input wire i_request_pending,    // 请求寄存器内存在有效候选
  input wire [31:p_word_shift] i_capture_tag,        // 本周期选中的请求地址标签
  input wire [31:0]            i_incoming_address,   // 待接收描述符的完整首地址
  input wire [31:0]            i_columns,            // 待接收描述符的有效列数
  input wire i_one_row,            // 待接收描述符只有一行
  input wire i_narrow,             // 待接收描述符限制输出通道数量
  input wire i_input_s16,          // 输入样本占两个字节
  input wire i_fast,               // 待接收描述符的快速上下文有效
  input wire i_padding,            // 待接收描述符的首位置需要填充
  input wire i_group_fits,         // 待接收描述符的列数处于当前通道组内
  input wire i_word_hit,           // 待接收描述符命中运行数据字或当前响应
  output wire o_prepared_pending,   // 准备项首字已经提交读取候选
  output wire o_active_pending,     // 运行项正在等待其首字响应
  output wire [31:p_word_shift] o_prepared_tag,       // 准备项实际首地址的数据字标签
  output wire o_prepared_word_ready,// 准备项可以复用已存在的数据字
  output wire o_single_word,        // 准备项可在一个输出拍和一个数据字内完成
  output wire o_request_cancel      // 当前请求复用前一准备项的数据字
);

  logic o_active_pending_int;
  logic o_prepared_pending_int;
  logic [31:p_word_shift] o_prepared_tag_int;
  logic o_prepared_word_ready_int;
  logic                    prepared_shape_q;
  logic [p_word_shift-1:0] prepared_offset_q;
  logic [31:0]             prepared_bytes_q;
  logic                    prepared_word_fits;
  logic                    compare_valid_q;
  logic                    compare_candidate_q;
  logic                    compare_fast_q;
  logic                    compare_hit_q;
  logic                    tag_match;

  localparam int TAG_WIDTH       = 32 - p_word_shift;
  localparam int TAG_GROUP_WIDTH = 3; // 每组 3 位比较仅需 6 输入，单级 LUT6 完成
  localparam int TAG_GROUP_COUNT = (TAG_WIDTH + TAG_GROUP_WIDTH - 1) / TAG_GROUP_WIDTH;

  logic [TAG_GROUP_COUNT-1:0] compare_tag_equal_group_q;
  logic                       incoming_shape_ready;

  // 列范围与数据格式独立于填充比较准备，填充结果只参与保存前的最后选择。
  assign incoming_shape_ready = i_fast && i_one_row && (i_columns <= 32'(p_lanes)) &&
      (!i_narrow || (i_columns <= 32'(p_narrow_lanes))) && i_group_fits;

  // 首地址低位和传输字节数在接收边沿保存，范围加法位于寄存器之后。
  conv_descriptor_word_span #(.p_word_shift(p_word_shift)) u_word_span (
    .i_offset (prepared_offset_q),
    .i_bytes  (prepared_bytes_q),
    .o_inside (prepared_word_fits)
  );
  assign o_single_word = prepared_shape_q && prepared_word_fits;

  always_ff @(posedge i_clk) begin
    if (i_accept) begin
      o_prepared_tag_int        <= i_incoming_address[31:p_word_shift];
      prepared_offset_q     <= i_incoming_address[p_word_shift-1:0];
      prepared_bytes_q      <= i_columns << i_input_s16;
      prepared_shape_q      <= incoming_shape_ready && !i_padding;
      o_prepared_word_ready_int <= i_word_hit;
    end else if (o_request_cancel) begin
      o_prepared_word_ready_int <= 1'b1;
    end
  end

  // 按三位分组并行比较标签相等性，单级 LUT6 直驱寄存，捕获后只需归并各组结果。
  for (genvar tag_group = 0; tag_group < TAG_GROUP_COUNT; tag_group++) begin : g_tag_match
    localparam int GROUP_LSB       = p_word_shift + tag_group * TAG_GROUP_WIDTH;
    localparam int GROUP_REMAINING = 32 - GROUP_LSB;
    localparam int GROUP_WIDTH     = (GROUP_REMAINING < TAG_GROUP_WIDTH) ? GROUP_REMAINING : TAG_GROUP_WIDTH;
    logic group_equal;

    assign group_equal = (i_capture_tag[GROUP_LSB +: GROUP_WIDTH] ==
                          o_prepared_tag_int[GROUP_LSB +: GROUP_WIDTH]);
    always_ff @(posedge i_clk) begin
      if (i_request_write) begin
        compare_tag_equal_group_q[tag_group] <= group_equal;
      end
    end
  end

  assign tag_match        = &compare_tag_equal_group_q;
  assign o_request_cancel = p_enabled && compare_valid_q && i_request_pending && tag_match;
  // 分别保存独立资格和命中结果，在需要取消重复请求时合并。
  assign compare_valid_q  = compare_candidate_q && compare_fast_q && !compare_hit_q;

  // 接收新项时写入其标志，提交时读取旧准备项标志；重复请求不进入缓存队列。
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) begin
      o_prepared_pending_int  <= 1'b0;
      o_active_pending_int    <= 1'b0;
      compare_candidate_q <= 1'b0;
      compare_fast_q      <= 1'b0;
      compare_hit_q       <= 1'b0;
    end else if (i_configure || i_error) begin
      o_prepared_pending_int  <= 1'b0;
      o_active_pending_int    <= 1'b0;
      compare_candidate_q <= 1'b0;
      compare_fast_q      <= 1'b0;
      compare_hit_q       <= 1'b0;
    end else begin
      if (i_request_write) begin
        compare_candidate_q <= p_enabled && i_read_candidate && i_prepared_valid &&
            o_single_word && (o_prepared_pending_int || o_prepared_word_ready_int);
        compare_fast_q      <= i_fast;
        compare_hit_q       <= i_word_hit;
      end
      if (i_accept) begin
        o_prepared_pending_int <= i_read_fire;
      end else if (i_commit || o_request_cancel) begin
        o_prepared_pending_int <= 1'b0;
      end
      if (i_commit) begin
        o_active_pending_int <= o_prepared_pending_int && !o_request_cancel;
      end else if (i_response_consumed) begin
        o_active_pending_int <= 1'b0;
      end
    end
  end

  assign o_active_pending = o_active_pending_int;
  assign o_prepared_pending = o_prepared_pending_int;
  assign o_prepared_tag = o_prepared_tag_int;
  assign o_prepared_word_ready = o_prepared_word_ready_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/descriptor/admission/conv_descriptor_phase_context.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 分别准备运行阶段和描述符检查阶段的接收、提交与提前准备资格。
// 检查阶段的数据字命中仅参与末级选择，保持各输出原有的周期和四态传播。
module conv_descriptor_phase_context (
  input wire [3:0] i_current,       // 当前状态的空闲、保存字、填充和缓存等待四位
  input wire i_check,               // 当前周期检查已经提交的描述符
  input wire i_read_pending,        // 描述符首字请求正在等待返回
  input wire [2:0] i_word_source,   // 描述符首字的填充、保存字命中和运行字命中资格
  input wire i_write_ready,         // 下游能够接收当前输出
  input wire i_row_last,            // 当前输出行为描述符最后一行
  output wire [2:0] o_base,          // 空闲、保存字和缓存响应三类输出阶段的前置条件
  output wire [2:0] o_commit,        // 空闲、保存字和缓存响应三类提交的阶段条件
  output wire o_early,              // 当前运行项处于保存字、填充或缓存等待阶段
  output wire [2:0] o_unready_base,  // 独立于下游接收能力的三类阶段候选
  output wire [2:0] o_unready_commit // 独立于下游接收能力的三类提交候选
);

  //! 0. 辅助信号
  //! -------------


  logic [2:0] o_base_int;
  logic [2:0] o_commit_int;
  logic o_early_int;
  logic [2:0] o_unready_base_int;
  logic [2:0] o_unready_commit_int;
  logic base_enable, wait_active;
  logic [1:0] saved_candidate;
  logic [1:0] early_candidate;
  logic [3:0] reference_mode;
  logic [2:0] reference_base, reference_commit;
  logic reference_early;

  //! 1. 并行准备阶段条件
  //! ---------------------

  assign base_enable = i_write_ready && i_row_last;
  assign wait_active = (!i_check && i_current[3]) || (i_check && i_read_pending);
  assign saved_candidate[0] = i_row_last && !i_check && (|i_current[2:1]);
  assign saved_candidate[1] = i_row_last && i_check && !i_read_pending;
  assign early_candidate[0] = !i_check && (|i_current[3:1]);
  assign early_candidate[1] = i_check;

  //! 2. 保持完整状态选择的四态行为
  //! -------------------------------

  always_comb begin
    reference_mode = i_current;
    if (i_check) begin
      if (i_read_pending) reference_mode = 4'b1000;
      else if (|i_word_source) reference_mode = i_word_source[0] ? 4'b0100 : 4'b0010;
      else reference_mode = 4'b0000;
    end
  end
  assign reference_base[0] = i_current[0];
  assign reference_base[1] = base_enable && (|reference_mode[2:1]);
  assign reference_base[2] = base_enable && reference_mode[3];
  assign reference_commit[0] = reference_mode[0];
  assign reference_commit[1] = reference_base[1];
  assign reference_commit[2] = reference_base[2];
  assign reference_early = |reference_mode[3:1];

  //! 3. 在末级合并数据字资格
  //! -------------------------

  always_comb begin
    o_base_int = reference_base;
    o_commit_int = reference_commit;
    o_early_int = reference_early;
    o_unready_base_int = {i_row_last && reference_mode[3], i_row_last && (|reference_mode[2:1]), i_current[0]};
    o_unready_commit_int = {o_unready_base_int[2:1], reference_mode[0]};
    o_base_int[0] = i_current[0];
    o_unready_base_int[1] = saved_candidate[0] || (saved_candidate[1] && (|i_word_source));
    o_unready_base_int[2] = i_row_last && wait_active;
    o_unready_commit_int = {o_unready_base_int[2:1], !i_check && i_current[0]};
    o_base_int[1] = i_write_ready && o_unready_base_int[1];
    o_base_int[2] = i_write_ready && o_unready_base_int[2];
    o_commit_int[0] = !i_check && i_current[0];
    o_commit_int[1] = o_base_int[1];
    o_commit_int[2] = o_base_int[2];
    o_early_int = early_candidate[0] || (early_candidate[1] && (i_read_pending || (|i_word_source)));

  end


  assign o_base = o_base_int;
  assign o_commit = o_commit_int;
  assign o_early = o_early_int;
  assign o_unready_base = o_unready_base_int;
  assign o_unready_commit = o_unready_commit_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/descriptor/admission/conv_descriptor_run_admission.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// =============================================================================
// 模块名：conv_descriptor_run_admission
// 功能描述：
//   使用共用的运行阶段候选形成描述符接收（o_ready）与提交（o_commit）资格；
//   保存字和响应阶段直接共用完成条件，下游接收能力仅参与末级许可。
// 优化说明：
//   综合模式下移除多余的 keep_hierarchy 与中间节点 keep 属性，允许综合器将
//   i_chunk_end 与 output_context/prepared_ready 合并进更浅的 LUT6 级数，
//   缩短 stream -> admission -> runtime_registers 关键路径。
// =============================================================================
module conv_descriptor_run_admission #(
  parameter bit p_register_descriptor = 1'b1 // 是否启用输入描述符寄存流水级
) (
  input wire i_static_ready,    // 配置和准备阶段允许接收描述符
  input wire i_idle_context,    // 原始状态处于空闲阶段
  input wire i_saved_output,    // 保存字或填充阶段满足末行条件
  input wire i_response_output, // 缓存响应阶段满足末行条件
  input wire i_early_output,    // 当前运行项处于可以提前准备的输出阶段
  input wire i_check,           // 原始状态正在检查已提交的描述符
  input wire i_write_ready,     // 下游允许接收当前输出
  input wire i_row_last,        // 当前输出行为描述符最后一行
  input wire i_chunk_end,       // 当前输出完成描述符最后一列
  input wire i_prepared_valid,  // 准备槽保存有效描述符
  input wire i_error,           // 当前任务存在错误并禁止提交
  input wire i_fast,            // 输入描述符可以复用已保存的坐标
  input wire i_configure,       // 当前周期接收新的卷积配置
  input wire i_success,         // 当前缓存响应成功
  input wire i_failure,         // 当前缓存响应报告错误
  output wire o_ready,           // 当前周期可接收一个描述符
  output wire o_commit           // 当前周期可提交准备槽中的描述符
);


  logic o_commit_int;
  logic o_ready_int;
  logic ordinary;
  logic prepared_enabled;
  logic idle_commit;
  logic output_context;
  logic ordinary_ready;
  logic prepared_ready;
  logic early_ready;

  // 空闲提交和输出完成各自形成候选，末级共用下游接收条件。
  assign ordinary         = !p_register_descriptor || !i_prepared_valid;
  assign prepared_enabled = i_prepared_valid && !i_error;
  assign idle_commit      = !i_check && i_idle_context;
  assign output_context   = i_saved_output || (i_response_output && i_success);

  assign ordinary_ready   = ordinary && (i_idle_context || (i_write_ready && i_chunk_end && output_context));
  assign prepared_ready   = prepared_enabled && (idle_commit || (i_write_ready && i_chunk_end && output_context));
  assign early_ready      = p_register_descriptor && !i_prepared_valid && i_row_last &&
                            i_early_output && i_chunk_end && !i_failure;

`ifdef SYNTHESIS
  assign o_ready_int  = i_static_ready && !i_configure &&
                    (ordinary_ready || (i_fast && (prepared_ready || early_ready)));
  assign o_commit_int = prepared_ready;
`else
  logic reference_idle_commit;
  logic reference_commit;
  logic reference_early;
  logic reference_ready;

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
    o_ready_int  = reference_ready;
    o_commit_int = reference_commit;
    o_ready_int  = i_static_ready && !i_configure &&
        (ordinary_ready || (i_fast && (prepared_ready || early_ready)));
    o_commit_int = prepared_ready;

  end
`endif


  assign o_commit = o_commit_int;
  assign o_ready = o_ready_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/descriptor/admission/conv_im2col_admission.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 描述符配置许可、运行阶段和接收及提交资格。
module conv_im2col_admission #(
  parameter bit p_register_descriptor = 1'b1
) (
  input wire [2:0] i_config_phase,
  input wire [1:0] i_address_phase,
  input wire i_configured,
  input wire i_error,
  input wire [4:0] i_pending,
  input wire [3:0] i_current,
  input wire i_check,
  input wire i_read_pending,
  input wire [2:0] i_word_source,
  input wire i_write_ready,
  input wire i_row_last,
  input wire i_chunk_end,
  input wire i_prepared_valid,
  input wire i_fast,
  input wire i_configure,
  input wire i_success,
  input wire i_failure,
  output wire o_admission_ready,
  output wire o_ready_context,
  output wire o_ready,
  output wire o_commit
);
  logic static_ready;
  logic [2:0] base, unready_base, unused_commit, unused_unready_commit;
  logic early;
  logic [2:0] tile_base_context;
  logic [1:0] tile_context_ready;

  conv_descriptor_static_ready u_static_ready (
    .i_config_phase(i_config_phase), .i_address_phase(i_address_phase),
    .i_configured(i_configured), .i_error(i_error), .i_pending(i_pending),
    .o_ready(static_ready)
  );
  conv_descriptor_phase_context u_phase_context (
    .i_current(i_current), .i_check(i_check), .i_read_pending(i_read_pending),
    .i_word_source(i_word_source), .i_write_ready(i_write_ready), .i_row_last(i_row_last),
    .o_base(base), .o_commit(unused_commit), .o_early(early),
    .o_unready_base(unready_base), .o_unready_commit(unused_unready_commit)
  );
  assign o_admission_ready = static_ready && !i_configure;
  assign tile_base_context = base & {3{static_ready}};
  assign tile_context_ready[0] = tile_base_context[0] || (tile_base_context[1] && i_chunk_end);
  assign tile_context_ready[1] = tile_base_context[2] && i_chunk_end;
  assign o_ready_context = tile_context_ready[0] || (i_success && tile_context_ready[1]);
  conv_descriptor_run_admission #(.p_register_descriptor(p_register_descriptor)) u_admission (
    .i_static_ready(static_ready), .i_row_last(i_row_last), .i_write_ready(i_write_ready),
    .i_idle_context(unready_base[0]), .i_saved_output(unready_base[1]),
    .i_response_output(unready_base[2]), .i_early_output(early), .i_chunk_end(i_chunk_end),
    .i_prepared_valid(i_prepared_valid), .i_error(i_error), .i_check(i_check),
    .i_fast(i_fast), .i_configure(i_configure), .i_success(i_success), .i_failure(i_failure),
    .o_ready(o_ready), .o_commit(o_commit)
  );
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/descriptor/commit/conv_descriptor_prepared_address.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// =============================================================================
// 模块名：conv_descriptor_prepared_address
// 功能描述：
//   在描述符接收边沿选择已提前计算完成的首个字节地址；仿真模式下保留未知态
//   （X 态）按操作类型逐位传播的参考路径，综合模式下直接透传已选候选地址。
// =============================================================================
module conv_descriptor_prepared_address (
  input wire [31:0] i_base,            // 按描述符来源选择的地址起点
  input wire [31:0] i_candidate,       // 并行候选已经完成的首个字节地址
  input wire [9:0]  i_operation,       // 描述符保存的十种地址操作选择
  input wire [31:0] i_tap_step_bytes,  // 相邻核列之间的字节步长
  input wire [31:0] i_tap_wrap_bytes,  // 核列回绕时的字节步长
  input wire [31:0] i_tap_pair_bytes,  // 相邻核行之间的字节步长
  output wire [31:0]      o_address          // 接收边沿保存的完整首地址
);


  logic [31:0] o_address_int;
`ifdef SYNTHESIS
  logic unused_reference_inputs;
  assign unused_reference_inputs = ^{i_base, i_operation, i_tap_step_bytes, i_tap_wrap_bytes, i_tap_pair_bytes};
  assign o_address_int = i_candidate;
`else
  logic [31:0] selected_delta;
  logic [31:0] reference_address;
  logic        selected_carry;
  logic        unused_carry;

  always_comb begin
    selected_delta = 32'd0;
    selected_carry = 1'b0;
    unique case (1'b1)
      i_operation[1], i_operation[7]: selected_delta = i_tap_step_bytes;
      i_operation[2]:                 selected_delta = i_tap_wrap_bytes;
      i_operation[3]:                 selected_delta = i_tap_step_bytes << 1;
      i_operation[4]:                 selected_delta = i_tap_pair_bytes;
      i_operation[8]: begin
        selected_delta = ~i_tap_step_bytes;
        selected_carry = 1'b1;
      end
      i_operation[9]: begin
        selected_delta = ~i_tap_pair_bytes;
        selected_carry = 1'b1;
      end
      default: begin end
    endcase
  end

  assign {unused_carry, reference_address} =
    {1'b0, i_base} + {1'b0, selected_delta} + {32'd0, selected_carry};

  always_comb begin
    o_address_int = reference_address;
    o_address_int = i_candidate;
  end
`endif


  assign o_address = o_address_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/descriptor/commit/conv_descriptor_commit.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// =============================================================================
// 模块名：conv_descriptor_commit
// 功能描述：
//   完成已准备卷积描述符在提交阶段的目标坐标、线性像素索引、卷积核位置以及
//   通道组地址算术更新，同时输出当前提交坐标的有效边界标志，保持原有提交周期。
// 优化说明：
//   将坐标更新中的两路 35 位 DSP 分段前缀加法器替换为纯行为级定宽加法，消除
//   多余的分组前缀树 LUT 消耗，同时严格保持完整位宽模加与四态传播行为。
// =============================================================================
module conv_descriptor_commit #(
  parameter int p_size = 16,                      // 矩阵阵列尺寸（每分块最大行/列数）
  parameter int p_slot_w = 3,                     // 输出缓存槽索引位宽
  parameter int p_lanes = 2,                      // 每拍输出通道并行数
  parameter int p_line_bytes = 16,                // 缓存行字节宽度
  parameter bit p_register_descriptor = 1'b1,     // 是否启用输入描述符寄存流水级
  parameter bit p_prepared_address_complete = 1'b0, // 准备项是否已保存完整首地址
  parameter int p_coord_w = 35,                   // 有符号输入坐标位宽
  localparam int p_lane_bytes = p_lanes <= 4 ? 4 : (1 << $clog2(p_lanes)),
  localparam int p_cache_read_bytes = p_lane_bytes < p_line_bytes ? p_lane_bytes : p_line_bytes,
  localparam int p_word_shift = $clog2(p_cache_read_bytes),
  localparam int p_tile_count_w = $clog2(p_size+1),
  localparam int p_saved_group_lanes = p_lanes <= 16 ? p_lane_bytes : 4,
  localparam int p_prepared_tile_width = 458+2*p_coord_w+3*p_tile_count_w+p_slot_w+p_saved_group_lanes-p_word_shift
) (
  input wire [p_prepared_tile_width-1:0] i_prepared_tile_packed,  // 已保存的待提交描述符
  input wire [p_prepared_tile_width-1:0] i_preparing_tile_packed, // 当前周期准备的描述符
  input wire conv_im2col_pkg::conv_cfg_t       i_c,                     // 当前卷积配置
  input wire signed [32:0]               i_row_wrap_dx,           // 输出行回绕的水平坐标增量
  input wire signed [32:0]               i_tap_wrap_dx,           // 卷积核回绕的水平坐标增量
  input wire signed [32:0]               i_tap_wrap_pixels,       // 卷积核回绕的像素增量
  input wire signed [p_coord_w-1:0]      i_tap_pair_dx,           // 相邻核行之间的水平坐标增量
  input wire [31:0]                      i_tap_pair_pixels,       // 相邻核行之间的像素增量
  input wire [31:0]                      i_tap_step_bytes,        // 相邻核列的字节步长
  input wire [31:0]                      i_tap_wrap_bytes,        // 核列回绕的字节步长
  input wire [31:0]                      i_tap_pair_bytes,        // 相邻核行之间的字节步长
  input wire signed [p_coord_w-1:0]      i_ix,                    // 当前提交位置的水平坐标
  input wire signed [p_coord_w-1:0]      i_iy,                    // 当前提交位置的垂直坐标
  input wire [15:0]                      i_last_kernel_col_q,     // 卷积核末列的保存值
  input wire [p_tile_count_w-1:0]        i_active_columns,        // 提交描述符的有效归约列数
  input wire [32:0]                      i_next_group,            // 下一通道组的归约位置
  input wire [32:0]                      i_skip_group,            // 跳过一个通道组的归约位置
  output wire [p_prepared_tile_width-1:0] o_committing_tile_packed,// 完成操作计算的提交描述符
  output wire [1:0]                       o_coordinate_valid       // 当前提交坐标分别处于有效宽度和高度内
);

  //! 0. 辅助信号
  //! -------------

  localparam int p_prepared_count_w = p_tile_count_w;
  localparam int p_prepared_slot_w  = p_slot_w;
  localparam int p_prepared_coord_w = p_coord_w;
  `include "conv_im2col_prepared_tile.svh"

  prepared_tile_t prepared_tile_q;
  prepared_tile_t preparing_tile;
  prepared_tile_t committing_tile;
  logic [1:0]                  committing_coordinate_valid;
  logic [31:0]                 committing_address_delta;
  logic                        committing_address_carry;
  logic [1:0][31:0]            committing_address;
  logic signed [p_coord_w-1:0] committing_coordinate_dx;
  logic signed [p_coord_w-1:0] committing_coordinate_dy;
  logic [1:0]                  committing_coordinate_carry;
  logic [1:0][p_coord_w-1:0]   committing_coordinate;
  logic signed [2:0]           committing_tap_delta;
  logic signed [2:0]           committing_kernel_x_delta;
  logic signed [2:0]           committing_kernel_y_delta;
  logic [31:0]                 committing_pixel_delta;
  logic [15:0]                 committing_kernel_x_base;
  logic [9:0]                  committing_operation;
  logic                        committing_pixel_carry;
  logic [31:0]                 committing_tap;
  logic [15:0]                 committing_kernel_x;
  logic [15:0]                 committing_kernel_y;
  logic [31:0]                 committing_pixel;
  logic                        committing_kernel_last;

  //! 1. 计算提交字段
  //! -----------------

  assign prepared_tile_q = prepared_tile_t'(i_prepared_tile_packed);
  assign preparing_tile  = prepared_tile_t'(i_preparing_tile_packed);

    // 末列关系直接比较模加等式，坐标保存与末列检查并行完成。
    conv_kernel_step_equal u_last (
      .i_base  (committing_kernel_x_base),
      .i_step  (committing_kernel_x_delta),
      .i_last  (i_last_kernel_col_q),
      .o_equal (committing_kernel_last)
    );
  

  assign committing_operation = prepared_tile_q.operation;

  always_comb begin
    committing_coordinate_dx    = '0;
    committing_coordinate_dy    = '0;
    committing_coordinate_carry = 2'b00;
    unique case (1'b1)
      committing_operation[1], committing_operation[7]: begin
        committing_coordinate_dx = p_coord_w'(i_c.dilation_w);
      end
      committing_operation[2]: begin
        committing_coordinate_dx = p_coord_w'(i_tap_wrap_dx);
        committing_coordinate_dy = p_coord_w'(i_c.dilation_h);
      end
      committing_operation[3]: begin
        committing_coordinate_dx = p_coord_w'(i_c.dilation_w) << 1;
      end
      committing_operation[4]: begin
        committing_coordinate_dx = i_tap_pair_dx;
        committing_coordinate_dy = p_coord_w'(i_c.dilation_h);
      end
      committing_operation[5]: begin
        committing_coordinate_dx = prepared_tile_q.row_wrap ? p_coord_w'(i_row_wrap_dx) : p_coord_w'(i_c.stride_w);
        committing_coordinate_dy = prepared_tile_q.row_wrap ? p_coord_w'(i_c.stride_h)  : '0;
      end
      committing_operation[8]: begin
        committing_coordinate_dx       = ~p_coord_w'(i_c.dilation_w);
        committing_coordinate_carry[0] = 1'b1;
      end
      committing_operation[9]: begin
        committing_coordinate_dx       = p_coord_w'(i_c.dilation_w);
        committing_coordinate_dy       = ~p_coord_w'(i_c.dilation_h);
        committing_coordinate_carry[1] = 1'b1;
      end
      default: ;
    endcase
  end

  for (genvar axis = 0; axis < 2; axis++) begin : g_commit_coordinate
    logic [p_coord_w-1:0] coordinate_i_a;
    logic [p_coord_w-1:0] coordinate_i_b;
    logic                 coordinate_i_carry;
    logic                 unused_sum_carry;

    assign coordinate_i_a     = (axis == 0) ? prepared_tile_q.input_x : prepared_tile_q.input_y;
    assign coordinate_i_b     = (axis == 0) ? committing_coordinate_dx : committing_coordinate_dy;
    assign coordinate_i_carry = committing_coordinate_carry[axis];

    assign {unused_sum_carry, committing_coordinate[axis]} =
      {1'b0, coordinate_i_a} + {1'b0, coordinate_i_b} + {{p_coord_w{1'b0}}, coordinate_i_carry};
  end

  for (genvar axis = 0; axis < 2; axis++) begin : g_commit_bound
      assign committing_coordinate_valid[axis] =
        (axis == 0 ? $unsigned(i_ix) : $unsigned(i_iy)) < p_coord_w'(axis == 0 ? i_c.input_w : i_c.input_h);
    
  end

  always_comb begin
    committing_kernel_x_base  = prepared_tile_q.kernel_x;
    committing_tap_delta      = 3'sd0;
    committing_kernel_x_delta = 3'sd0;
    committing_kernel_y_delta = 3'sd0;
    committing_pixel_delta    = 32'd0;
    committing_pixel_carry    = 1'b0;
    unique case (1'b1)
      committing_operation[1]: begin
        committing_tap_delta      = 3'sd1;
        committing_kernel_x_delta = 3'sd1;
        committing_pixel_delta    = {16'd0, i_c.dilation_w};
      end
      committing_operation[2]: begin
        committing_tap_delta      = 3'sd1;
        committing_kernel_x_base  = 16'd0;
        committing_kernel_y_delta = 3'sd1;
        committing_pixel_delta    = 32'(i_tap_wrap_pixels);
      end
      committing_operation[3]: begin
        committing_tap_delta      = 3'sd2;
        committing_kernel_x_base  = 16'd0;
        committing_kernel_x_delta = 3'sd2;
        committing_pixel_delta    = {16'd0, i_c.dilation_w} << 1;
      end
      committing_operation[4]: begin
        committing_tap_delta      = 3'sd2;
        committing_kernel_x_delta = -3'sd1;
        committing_kernel_y_delta = 3'sd1;
        committing_pixel_delta    = i_tap_pair_pixels;
      end
      committing_operation[7]: begin
        committing_tap_delta      = 3'sd1;
        committing_kernel_x_delta = 3'sd1;
        committing_pixel_delta    = {16'd0, i_c.dilation_w};
      end
      committing_operation[8]: begin
        committing_tap_delta      = -3'sd1;
        committing_kernel_x_delta = -3'sd1;
        committing_pixel_delta    = ~{16'd0, i_c.dilation_w};
        committing_pixel_carry    = 1'b1;
      end
      committing_operation[9]: begin
        committing_tap_delta      = -3'sd2;
        committing_kernel_x_base  = 16'd0;
        committing_kernel_x_delta = 3'sd1;
        committing_kernel_y_delta = -3'sd1;
        committing_pixel_delta    = ~i_tap_pair_pixels;
        committing_pixel_carry    = 1'b1;
      end
      default: ;
    endcase
  end

  conv_full_address_add u_tap_index (
    .i_a   (prepared_tile_q.tap),
    .i_b   (32'($signed(committing_tap_delta))),
    .o_sum (committing_tap)
  );
  assign committing_kernel_x = committing_kernel_x_base + 16'($signed(committing_kernel_x_delta));
  assign committing_kernel_y = prepared_tile_q.kernel_y + 16'($signed(committing_kernel_y_delta));

  conv_descriptor_add #(.p_width(32)) u_pixel_sum (
    .i_a     (prepared_tile_q.pixel),
    .i_b     (committing_pixel_delta),
    .i_carry (committing_pixel_carry),
    .o_sum   (committing_pixel)
  );

  always_comb begin
    committing_address_delta = 32'd0;
    committing_address_carry = 1'b0;
    unique case (1'b1)
      committing_operation[1], committing_operation[7]: committing_address_delta = i_tap_step_bytes;
      committing_operation[2]: committing_address_delta = i_tap_wrap_bytes;
      committing_operation[3]: committing_address_delta = i_tap_step_bytes << 1;
      committing_operation[4]: committing_address_delta = i_tap_pair_bytes;
      committing_operation[8]: begin
        committing_address_delta = ~i_tap_step_bytes;
        committing_address_carry = 1'b1;
      end
      committing_operation[9]: begin
        committing_address_delta = ~i_tap_pair_bytes;
        committing_address_carry = 1'b1;
      end
      default: ;
    endcase
  end

  for (genvar address_port = 0; address_port < 2; address_port++) begin : g_commit_address
    if (p_register_descriptor && p_prepared_address_complete && address_port == 0) begin : g_complete
      assign committing_address[address_port] = prepared_tile_q.address;
    end else begin : g_registered
      logic [31:0] address_i_a;
      logic [31:0] address_i_b;
      logic        address_i_carry;
      logic [31:0] address_sum;

      assign address_i_a     = (address_port == 0) ? prepared_tile_q.address : prepared_tile_q.group_address;
      assign address_i_b     = committing_address_delta;
      assign address_i_carry = committing_address_carry;

      // 提交阶段计算尚未完成的地址，与数据字匹配独立执行。
      conv_descriptor_address_add #(.p_width(32)) u_address_sum (
        .i_a     (address_i_a),
        .i_b     (address_i_b),
        .i_carry (address_i_carry),
        .o_sum   (address_sum)
      );
      assign committing_address[address_port] = address_sum;
     end
  end

  always_comb begin
    committing_tile = p_register_descriptor ? prepared_tile_q : preparing_tile;
      committing_tile.active_columns = i_active_columns;
      committing_tile.next_group     = i_next_group;
      committing_tile.skip_group     = i_skip_group;
      committing_tile.address        = committing_address[0];
      committing_tile.group_address  = committing_address[1];
      committing_tile.input_x        = $signed(committing_coordinate[0]);
      committing_tile.input_y        = $signed(committing_coordinate[1]);
      committing_tile.kernel_last    = committing_kernel_last;
      committing_tile.tap            = committing_tap;
      committing_tile.kernel_x       = committing_kernel_x;
      committing_tile.kernel_y       = committing_kernel_y;
      committing_tile.pixel          = committing_pixel;
      committing_tile.padding        = 1'b0;
      committing_tile.word_hit       = 1'b0;
    
  end

  //! 2. 输出提交结果
  //! -----------------

  assign o_committing_tile_packed = committing_tile;
  assign o_coordinate_valid       = committing_coordinate_valid;

endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/descriptor/range/conv_descriptor_position.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// =============================================================================
// 模块名：conv_descriptor_position
// 功能描述：
//   在描述符提交时计算并保存当前空间分块的下一空间起点（position + rows），
//   后续描述符到达时直接与保存的终点比较，判断待接收分块是否紧随当前分块。
// 优化说明：
//   1. 综合模式下移除中间节点 keep 属性及子模块层次屏障，采用纯行为级分层
//      归并，使末级 2 输入与门可与下游 u_next_tile_context 合并，减少 1 级 LUT；
//   2. 综合模式下用纯行为级 32 位加法替代 parallel_prefix_add，削减 LUT 面积。
// =============================================================================
module conv_descriptor_position #(
  parameter int unsigned p_count_width = 5 // 分块行数计数字段位宽
) (
  input wire clk,               // 描述符时钟
  input wire rst_n,             // 异步低有效复位
  input wire i_configure,       // 当前周期接收新配置
  input wire i_commit,          // 当前周期提交描述符
  input wire i_invalid,         // 提交描述符未通过范围检查
  input wire [31:0]              i_commit_position, // 提交描述符的空间起点
  input wire [p_count_width-1:0] i_commit_rows,     // 提交描述符的有效行数
  input wire [31:0]              i_position,        // 当前描述符的空间起点
  input wire [p_count_width-1:0] i_rows,            // 当前描述符的有效行数
  input wire [31:0]              i_target,          // 待接收描述符的空间起点
  output wire o_equal            // 待接收起点紧随当前分块
);

  //! 0. 辅助信号与常量
  //! -----------------


  logic o_equal_int;
  localparam int p_equal_groups  = (32 + 2) / 3;
  localparam int p_reduce_groups = (p_equal_groups + 5) / 6;

  logic [31:0]                position_end;
  logic [31:0]                position_sum_o_sum;
  logic [p_equal_groups-1:0]  position_group_equal;
  logic [p_reduce_groups-1:0] position_reduce_equal;
  logic                       saved_equal;

  //! 1. 准备空间终点
  //! ---------------

  assign position_sum_o_sum = i_commit_position + 32'(i_commit_rows);

  //! 2. 保存空间终点
  //! ---------------

  // 配置接收优先于描述符提交；无效描述符保持已有位置和行数。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      position_end <= 32'd0;
    end else if (i_configure) begin
    end else if (i_commit) begin
      if (!i_invalid) begin
        position_end <= position_sum_o_sum;
      end
    end
  end

  //! 3. 比较后续起点
  //! ---------------

  // 每组三位先比较，完整位置由各组结果并行归并。
  for (genvar group_index = 0; group_index < p_equal_groups; group_index++) begin : g_position_group
    localparam int p_first = group_index * 3;
    localparam int p_width = (32 - p_first < 3) ? (32 - p_first) : 3;
    assign position_group_equal[group_index] =
        (position_end[p_first +: p_width] == i_target[p_first +: p_width]);
  end

  // 六个三位比较结果组成一个归并组，完整比较仅需两级 LUT6 归并。
  for (genvar group_index = 0; group_index < p_reduce_groups; group_index++) begin : g_position_reduce
    localparam int p_first = group_index * 6;
    localparam int p_count = (p_equal_groups - p_first < 6) ? (p_equal_groups - p_first) : 6;
    assign position_reduce_equal[group_index] = &position_group_equal[p_first +: p_count];
  end

  assign saved_equal = &position_reduce_equal;

`ifdef SYNTHESIS
  logic unused_ref_inputs;
  assign unused_ref_inputs = ^{i_position, i_rows};
  assign o_equal_int           = saved_equal;
`else
  logic reference_match_o_equal;
  add_equal #(.p_width(32), .p_preserve_bits(1'b1), .p_keep_bits(1'b0)) u_reference_match (
    .i_a        (i_position),
    .i_b        (32'(i_rows)),
    .i_target   (i_target),
    .i_carry_in (1'b0),
    .o_equal    (reference_match_o_equal)
  );
  // 已知输入使用保存的终点；未知输入保留逐位进位关系的传播范围。
  always_comb begin
    o_equal_int = reference_match_o_equal;
    o_equal_int = saved_equal;
  end
`endif


  assign o_equal = o_equal_int;
endmodule

`default_nettype wire
