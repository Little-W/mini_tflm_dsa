`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/stream/group_selection/conv_group_range_choice.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 统一配置、描述符、归约解码和流式推进的组范围优先级，输出完整候选选择。
module conv_group_range_choice (
  input wire i_configure, // 当前周期接收新配置
  input wire i_commit, // 当前周期提交有效的快速描述符
  input wire [3:0] i_decoded_source, // 归约解码选择的四种起点范围
  input wire i_chunk_end, // 当前输出传输到达分块末列
  output wire [7:0] o_select // 传输、配置、描述符、四种解码和行首范围的选择位
);

  logic [7:0] o_select_int;
  always_comb begin
    o_select_int = '0;
    o_select_int[0] = !i_chunk_end;
    o_select_int[7] = i_chunk_end;
    case (1'b1)
      i_configure: o_select_int = 8'b00000010;
      i_commit: o_select_int = 8'b00000100;
      (|i_decoded_source): begin
        o_select_int = '0;
        o_select_int[6:3] = i_decoded_source;
      end
      default: ;
    endcase
  end

  assign o_select = o_select_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/stream/group_progress/conv_stream_format_range.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 各通道提前选择数据字覆盖许可，通道范围与后续列资格按两路分组归并。
module conv_stream_format_range #(
  parameter int p_lanes = 8
) (
  input wire i_first_allowed, // 当前首通道处于有效范围内
  input wire [p_lanes-1:0] i_static_lane, // 由列数和通道状态确定的范围
  input wire [p_lanes-1:0] i_word_s8, // 缓存字能够提供的八位样本范围
  input wire [p_lanes-1:0] i_word_s16, // 缓存字能够提供的十六位样本范围
  input wire [p_lanes-1:0] i_after_lane, // 各通道推进一列后的剩余范围
  input wire i_word_output, // 本次输出使用缓存数据字
  input wire i_input_s16, // 当前输入为十六位有符号样本
  output wire o_after // 当前输出推进后仍处于有效范围内
);

  localparam int p_data_groups = (p_lanes+1)/2;
  logic [p_data_groups-1:0] after_group;
  logic [p_lanes-1:0] word_lane, effective_word;
  for (genvar group_index = 0; group_index < p_data_groups; group_index++) begin : g_data
    localparam int p_first = group_index*2;
    localparam int p_bits = p_lanes-p_first < 2 ? p_lanes-p_first : 2;
    assign after_group[group_index] = &(~(i_static_lane[p_first+:p_bits] &
        effective_word[p_first+:p_bits]) | i_after_lane[p_first+:p_bits]);
  end
  assign word_lane = i_input_s16 ? i_word_s16 : i_word_s8;
  assign effective_word = {p_lanes{!i_word_output}} | word_lane;
  assign o_after = i_first_allowed && (&after_group);
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/stream/group_progress/conv_stream_group_end.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 直接结合通道组边界与各输出格式的覆盖范围，分别准备有效归约及尾部填充的组末标志。
module conv_stream_group_end #(
  parameter int p_lanes = 8,
  parameter int p_narrow_lanes = 8,
  parameter bit p_contiguous = 1'b1
) (
  input wire [p_lanes:0] i_group_range, // 当前通道组的逐通道剩余范围
  input wire [p_lanes-1:0] i_active_lane, // 各通道处于有效归约范围内
  input wire [p_lanes-1:0] i_column_lane, // 各通道处于当前分块列范围内
  input wire [p_lanes-1:0] i_word_s8, // 八位格式下缓存字能够覆盖的通道
  input wire [p_lanes-1:0] i_word_s16, // 十六位格式下缓存字能够覆盖的通道
  input wire i_narrow_output, // 当前输出受总线通道数限制
  input wire i_past_active, // 当前输出已经越过有效归约区域
  input wire i_word_output, // 当前输出使用缓存数据字
  input wire i_input_s16, // 输入样本使用十六位格式
  output wire o_end // 本次输出到达通道组末尾
);

  logic [p_lanes:0] boundary;
  logic [p_lanes-1:0] reference_available;
  logic reference_end;
  assign boundary[0] = !i_group_range[0];
  for (genvar lane = 0; lane < p_lanes; lane++) begin : g_boundary
    assign boundary[lane+1] = i_group_range[lane] && !i_group_range[lane+1];
    assign reference_available[lane] = (!i_narrow_output || lane < p_narrow_lanes) &&
        (i_past_active || (i_group_range[lane] && i_active_lane[lane])) && i_column_lane[lane] &&
        (!i_word_output || (i_input_s16 ? i_word_s16[lane] : i_word_s8[lane]));
  end
  logic [p_lanes:0] reference_selected;
  assign reference_selected[0] = !reference_available[0];
  for (genvar step = 1; step <= p_lanes; step++) begin : g_reference_selected
    if (step == p_lanes) begin : g_last
      assign reference_selected[step] = reference_available[step-1];
    end else begin : g_contiguous
      assign reference_selected[step] = reference_available[step-1] && !reference_available[step];
        end
  end
  assign reference_end = |(reference_selected & boundary);
  begin : g_contiguous
    logic [p_lanes-1:0] base_lane;
    logic [p_lanes:0] boundary_available;
    logic parallel_end;
    for (genvar lane = 0; lane < p_lanes; lane++) begin : g_lane
      assign base_lane[lane] = (!i_narrow_output || lane < p_narrow_lanes) && i_column_lane[lane] &&
          (!i_word_output || (i_input_s16 ? i_word_s16[lane] : i_word_s8[lane]));
    end
    // 零长度边界已经排除了有效归约通道，填充阶段再检查零号列的可用性。
    assign boundary_available[0] = !i_past_active || !base_lane[0];
    for (genvar step = 1; step <= p_lanes; step++) begin : g_boundary_available
      logic following_available;
      if (step == p_lanes) begin : g_final
        assign following_available = 1'b0;
      end else begin : g_following
        assign following_available = base_lane[step];
      end
      // 组末边界要求下一通道越界，有效归约阶段直接检查前一通道资格。
      assign boundary_available[step] = base_lane[step-1] &&
          (i_past_active ? !following_available : i_active_lane[step-1]);
    end
    conv_group_range_select #(.p_choices(p_lanes+1), .p_width(1)) u_boundary (
      .i_select(boundary), .i_data(boundary_available), .o_data(parallel_end)
    );
    assign o_end = parallel_end;
  end
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/stream/chunk_end/conv_stream_chunk_end.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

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
  input wire [p_lanes:0]   i_column_lane,   // 当前及下一通道位于分块列范围内
  input wire [p_lanes-1:0] i_group_lane,    // 各通道位于当前通道组范围内
  input wire [p_lanes-1:0] i_active_lane,   // 各通道位于有效归约范围内
  input wire [p_lanes-1:0] i_word_s8,       // 八位格式下缓存字能够覆盖的通道
  input wire [p_lanes-1:0] i_word_s16,      // 十六位格式下缓存字能够覆盖的通道
  input wire i_narrow_output, // 当前输出受总线通道数限制
  input wire i_past_active,   // 当前输出已经越过有效归约区域
  input wire i_word_output,   // 当前输出使用缓存数据字
  input wire i_input_s16,     // 输入样本使用十六位格式
  output wire o_end            // 本次输出到达分块行末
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

  assign o_end = parallel_end;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/stream/control/conv_im2col_stream_control.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 行、核位置及组内推进分别计算，末级独热选择只接收运行位置条件。
module conv_im2col_stream_control (
  input wire i_chunk_end, // 当前输出到达分块末列
  input wire i_row_last, // 当前输出处于分块末行
  input wire i_row_base_valid, // 当前行起点上下文有效
  input wire i_geometry_tile, // 当前分块采用几何计算路径
  input wire i_next_row_padding, // 下一行起点需要填充
  input wire i_next_row_word_hit, // 下一行起点命中可用的数据字
  input wire i_row_coordinate_valid, // 下一行的输入坐标上下文有效
  input wire i_past_active, // 当前输出已经越过有效归约范围
  input wire i_active_after, // 推进后仍处于有效归约范围
  input wire i_group_end, // 当前输出到达通道组末尾
  input wire i_coordinate_address_valid, // 当前输入坐标和地址上下文有效
  input wire i_next_tap_padding, // 下一卷积核位置需要填充
  input wire i_next_word_equal, // 下一位置命中保存的数据字
  input wire i_next_tap_l0_hit, // 下一卷积核位置命中本地 L0 字缓冲
  input wire i_padding, // 当前输入位置需要填充
  input wire i_tap_context, // 下一卷积核位置可直接发起读取
  input wire i_word_boundary, // 当前推进越过数据字边界
  input wire i_stream_eligible, // 流式推进具备读取资格
  output wire conv_im2col_frontend_pkg::st_t o_state, // 本次输出后采用的运行状态
  output wire o_request_selected, // 选择输出推进读取请求
  output wire o_row_selected, // 选择下一行读取请求
  output wire o_tap_selected // 选择下一卷积核读取请求
);
  import conv_im2col_frontend_pkg::*;

  st_t row_state, tap_state, column_state;
  logic row_request, tap_request, column_request;
  logic [3:0] source_select;
  logic [3:0][29:0] candidate;
  logic [29:0] selected;

  always_comb begin
    row_state = FETCH;
    row_request = 1'b0;
    if (i_row_last) row_state = IDLE;
    else if (i_row_base_valid && !i_geometry_tile) begin
      if (i_next_row_padding) row_state = ZERO_STREAM;
      else if (i_next_row_word_hit) row_state = STREAM;
      else row_request = 1'b1;
    end else if (i_row_coordinate_valid) row_state = ADDRESS;
    else row_state = COORD;

    tap_state = FETCH;
    tap_request = 1'b0;
    if (i_coordinate_address_valid) begin
      if (i_next_tap_padding) tap_state = ZERO_STREAM;
      else if (i_next_tap_l0_hit || (i_next_word_equal && !i_padding)) tap_state = STREAM;
      else tap_request = i_tap_context;
    end else tap_state = ADDRESS;

    column_state = FETCH;
    column_request = 1'b0;
    if (i_padding) column_state = ZERO_STREAM;
    else if (!i_word_boundary) column_state = STREAM;
    else column_request = i_stream_eligible;
  end
  assign source_select[0] = i_chunk_end;
  assign source_select[1] = !i_chunk_end && (i_past_active || !i_active_after);
  assign source_select[2] = !i_chunk_end && !i_past_active && i_active_after && i_group_end;
  assign source_select[3] = !i_chunk_end && !i_past_active && i_active_after && !i_group_end;
  logic row_selected, tap_selected, column_selected;
  conv_stream_row_request u_row_request (
    .i_selected(source_select[0]), .i_last(i_row_last), .i_base_valid(i_row_base_valid),
    .i_geometry(i_geometry_tile), .i_padding(i_next_row_padding),
    .i_word_hit(i_next_row_word_hit), .o_request(row_selected)
  );
  conv_stream_tap_request u_tap_request (
    .i_selected(source_select[2]), .i_address_valid(i_coordinate_address_valid),
    .i_next_padding(i_next_tap_padding), .i_word_equal(i_next_word_equal),
    .i_padding(i_padding), .i_context(i_tap_context), .i_l0_hit(i_next_tap_l0_hit),
    .o_request(tap_selected)
  );
  conv_stream_column_request u_column_request (
    .i_selected(source_select[3]), .i_padding(i_padding), .i_boundary(i_word_boundary),
    .i_eligible(i_stream_eligible), .o_request(column_selected)
  );
  logic [2:0] request_selected;
  assign request_selected = {tap_selected, row_selected, tap_selected || column_selected};
  assign candidate[0] = {1'b0, row_request, 1'b0, row_state};
  assign candidate[1] = {3'b000, ZERO_STREAM};
  assign candidate[2] = {tap_request, 1'b0, tap_request, tap_state};
  assign candidate[3] = {2'b00, column_request, column_state};
  onehot_mux #(.p_choices(4), .p_width(30)) u_state_choice (
    .i_select(source_select), .i_data(candidate), .o_data(selected)
  );
  assign o_state = conv_im2col_frontend_pkg::st_t'(selected[26:0]);
  assign {o_tap_selected, o_row_selected, o_request_selected} = request_selected;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/stream/conv_im2col_stream_helpers.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// Consolidated single-caller domain helper modules (33 modules).

// --- conv_cfg_skip_group.sv ---
// 计算配置归约起点加上两倍通道组宽度，保留完整三十三位地址。
module conv_cfg_skip_group (
  input wire [31:0] i_reduction,
  input wire [15:0] i_group_channels,
  output wire [32:0] o_result
);
  assign o_result = {1'b0, i_reduction} + {16'd0, i_group_channels, 1'b0};
endmodule

// --- conv_stream_address_select.sv ---
// 分别准备五种运行地址的写入资格，组末和列末条件直接选择对应来源。
module conv_stream_address_select (
  input wire i_commit, // 当前周期提交已经准备的描述符
  input wire i_invalid, // 提交描述符的范围无效
  input wire i_fast, // 提交描述符具备直接地址上下文
  input wire i_transfer, // 当前输出传输已经接受
  input wire i_chunk_end, // 当前传输到达分块行末
  input wire i_row_last, // 当前行是分块的最后一行
  input wire i_row_valid, // 下一行的地址上下文有效
  input wire i_geometry, // 当前分块使用几何访问方式
  input wire i_column_advance, // 当前传输继续推进有效归约列
  input wire i_group_end, // 当前传输到达通道组末尾
  input wire i_coordinate_valid, // 下一卷积核的地址上下文有效
  input wire i_address_channel, // 当前状态提交通道计算地址
  output wire [4:0] o_select // 描述符、行、卷积核、连续字节和通道地址的选择资格
);
  assign o_select[0] = i_commit && !i_invalid && i_fast;
  assign o_select[1] = i_transfer && i_chunk_end && !i_row_last && i_row_valid && !i_geometry;
  assign o_select[2] = i_transfer && i_column_advance && i_group_end && i_coordinate_valid;
  assign o_select[3] = i_transfer && i_column_advance && !i_group_end;
  assign o_select[4] = i_address_channel;
endmodule

// --- conv_stream_group_value.sv ---
// 先形成解码及运行阶段的通道范围，再由配置和描述符提交选择完整结果。
module conv_stream_group_value #(
  parameter int p_width = 9
) (
  input wire i_configure, // 当前周期接收新配置
  input wire i_commit, // 当前周期提交有效的快速描述符
  input wire [3:0] i_decoded_source, // 四种归约解码结果的选择位
  input wire i_chunk_end, // 当前传输到达分块末列
  input wire [7:0][p_width-1:0] i_candidate, // 推进、配置、提交、四种解码及行首范围
  output wire [p_width-1:0] o_value // 当前事件需要保存的通道范围
);

  logic [p_width-1:0] o_value_int;
  logic [p_width-1:0] decoded_value, running_value;
  logic [p_width-1:0] operation_value;
  logic [7:0] reference_select;
  logic [p_width-1:0] reference_value;
  conv_group_range_select #(.p_choices(4), .p_width(p_width)) u_decoded (
    .i_select(i_decoded_source), .i_data(i_candidate[6:3]), .o_data(decoded_value)
  );
  assign running_value = i_chunk_end ? i_candidate[7] : i_candidate[0];
  assign operation_value = (|i_decoded_source) ? decoded_value : running_value;
  // 完整优先选择保留未知控制值的逐位传播。
  conv_group_range_choice u_reference_select (
    .i_configure(i_configure), .i_commit(i_commit), .i_decoded_source(i_decoded_source),
    .i_chunk_end(i_chunk_end), .o_select(reference_select)
  );
  always_comb begin
    reference_value = '0;
    for (int source = 0; source < 8; source++)
      reference_value |= {p_width{reference_select[source]}} & i_candidate[source];
  end
  always_comb begin
    o_value_int = reference_value;
    o_value_int = i_configure ? i_candidate[1] :
              i_commit ? i_candidate[2] : operation_value;
  end

  assign o_value = o_value_int;
endmodule

// --- conv_stream_request_eligible.sv ---
// 同时归并列、归约、通道组和缓存字的推进结果，形成连续读取资格。
module conv_stream_request_eligible (
  input wire i_zero_stream, // 当前状态仅输出补零数据
  input wire i_column_after, // 本次输出之后仍有分块列
  input wire i_active_after, // 本次输出之后仍有有效归约数据
  input wire i_group_after, // 本次输出之后仍有同组通道
  input wire i_word_boundary, // 本次输出跨过当前缓存字边界
  output wire o_eligible // 当前输出完成后允许连续读取缓存字
);
  assign o_eligible = !i_zero_stream && i_column_after && i_active_after &&
      i_group_after && i_word_boundary;
endmodule

// --- conv_stream_row_request_context.sv ---
// 模块作用：提前归并下一行读取的静态条件和输出阶段，字命中仅控制末级请求资格。
module conv_stream_row_request_context (
  input wire [5:0] i_condition, // 地址有效、块结束、仍有下一行、行基址有效、普通坐标和非填充条件
  input wire [2:0] i_phase, // 等待读取、补零输出和数据输出的阶段有效位
  input wire i_word_hit, // 下一行数据已经位于可复用的缓存字中
  output wire o_eligible, // 当前输出结束后需要读取下一行数据
  output wire o_context // 运行阶段允许采用下一行请求的地址和坐标
);
  logic base_ready;
  logic phase_ready;

  assign base_ready = &i_condition;
  assign phase_ready = base_ready && (|i_phase);
  assign o_eligible = base_ready && !i_word_hit;
  assign o_context = phase_ready && !i_word_hit;
endmodule

// --- conv_stream_word_select.sv ---
// 选择行切换、卷积核切换或连续地址对应的字内有效范围。
// 保留行末优先级和条件未知时逐位合并的四态语义。
module conv_stream_word_select #(
    parameter int unsigned p_bytes = 8
) (
    input wire i_chunk_end, // 当前输出分块到达行末。
    input wire i_group_end, // 当前传输到达通道组末尾。
    input wire i_coordinate_valid, // 下一卷积核坐标有效。
    input wire [p_bytes-1:0] i_row, // 下一输出行地址的字内范围。
    input wire [p_bytes-1:0] i_tap, // 下一卷积核地址的字内范围。
    input wire [p_bytes-1:0] i_step, // 连续地址的字内范围。
    output wire [p_bytes-1:0] o_available // 按当前运行事件选择的字内范围。
);
    assign o_available = i_chunk_end ? i_row :
        (i_group_end && i_coordinate_valid) ? i_tap : i_step;
endmodule

// --- conv_word_byte_range.sv ---
// 独立检查固定字节编号是否落在当前字内剩余范围中。
module conv_word_byte_range #(
  parameter int p_offset_width = 3,
  parameter int p_word_bytes = 8,
  parameter int p_byte_index = 0
) (
  input wire [p_offset_width-1:0] i_offset, // 当前地址在完整读取字内的字节偏移
  output wire o_available // 固定字节编号仍处于当前读取字的覆盖范围
);
  assign o_available = {1'b0, i_offset} < (p_offset_width+1)'(p_word_bytes-p_byte_index);
endmodule

// --- conv_stream_formatter.sv ---
// Select and format the samples covered by the current stream mask.
module conv_stream_formatter #(
  parameter int p_lanes = 2,
  parameter int p_word_shift = 2,
  parameter int p_cache_read_width = 32
) (
  input wire [p_cache_read_width-1:0] i_word,
  input wire [p_word_shift-1:0] i_byte_offset,
  input wire i_stream_context,
  input wire i_input_s16,
  input wire [8:0] i_input_offset,
  input wire [p_lanes-1:0] i_mask,
  output wire signed [15:0] o_data [p_lanes]
);

  logic signed [15:0] o_data_int [p_lanes];
  logic [p_cache_read_width-1:0] selected_word;
  logic [p_lanes-1:0][7:0] selected_s8_byte;
  logic [p_lanes-1:0][8:0] corrected_s8_sum;
  logic [p_lanes-1:0][15:0] corrected_s8_value;

  assign selected_word = i_word >> (8*i_byte_offset);
  for (genvar lane = 0; lane < p_lanes; lane++) begin : g_signed_byte_offset
    assign selected_s8_byte[lane] = 8'(selected_word >> (lane * 8));
    assign corrected_s8_value[lane] = {{7{corrected_s8_sum[lane][8]}}, corrected_s8_sum[lane]};
  end
  conv_im2col_sample_offsets #(.p_lanes(p_lanes)) u_sample_offsets (
    .i_data(selected_s8_byte), .i_offset(i_input_offset), .o_sum(corrected_s8_sum)
  );
  for (genvar lane = 0; lane < p_lanes; lane++) begin : g_formatter
    always_comb begin
      o_data_int[lane] = '0;
      if (i_stream_context && i_mask[lane]) begin
        if (i_input_s16)
          o_data_int[lane] = $signed(16'(selected_word >> (lane*16)));
        else
          o_data_int[lane] = $signed(corrected_s8_value[lane]);
      end
    end
  end

  assign o_data = o_data_int;
endmodule

// --- conv_stream_group_progress.sv ---
// Determine whether a transfer reaches or remains within its channel group.
module conv_stream_group_progress #(
  parameter int p_lanes = 8,
  parameter int p_narrow_lanes = 8,
  parameter bit p_contiguous = 1'b1
) (
  input wire [p_lanes:0] i_group_range,
  input wire [p_lanes-1:0] i_active_lane, i_column_lane, i_static_lane,
  input wire [p_lanes-1:0] i_word_s8, i_word_s16,
  input wire i_narrow_output, i_past_active, i_word_output, i_input_s16,
  output wire o_end, o_after
);
  conv_stream_group_end #(.p_lanes(p_lanes), .p_narrow_lanes(p_narrow_lanes),
      .p_contiguous(p_contiguous)) u_end (
    .i_group_range(i_group_range), .i_active_lane(i_active_lane), .i_column_lane(i_column_lane),
    .i_word_s8(i_word_s8), .i_word_s16(i_word_s16), .i_narrow_output(i_narrow_output),
    .i_past_active(i_past_active), .i_word_output(i_word_output), .i_input_s16(i_input_s16),
    .o_end(o_end)
  );
  conv_stream_format_range #(.p_lanes(p_lanes)) u_after (
    .i_first_allowed(i_group_range[0]), .i_static_lane(i_static_lane),
    .i_word_s8(i_word_s8), .i_word_s16(i_word_s16), .i_after_lane(i_group_range[p_lanes:1]),
    .i_word_output(i_word_output), .i_input_s16(i_input_s16), .o_after(o_after)
  );
endmodule

// --- conv_stream_group_selection.sv ---
// 解码并选择通道组范围寄存器的更新值。
module conv_stream_group_selection #(
  parameter int p_width = 9
) (
  input wire conv_im2col_frontend_pkg::st_t i_state, // 前端当前运行状态
  input wire i_q_nonzero, // 当前通道起点非零
  input wire i_prepared_valid, // 已准备的通道位置有效
  input wire i_group_shape, // 通道组支持按二次幂解码
  input wire i_group_three, // 通道组包含三个通道
  input wire i_q_before_limit, // 通道起点处于快速解码范围内
  input wire i_decode_match, // 通用解码到达通道起点
  input wire i_configure, // 当前周期接收配置
  input wire i_commit, // 当前周期接收描述符
  input wire i_chunk_end, // 当前传输到达输出行末
  input wire [7:0][p_width-1:0] i_candidate, // 八种通道范围候选值
  output wire [7:0] o_select, // 通道范围候选值选择位
  output wire [p_width-1:0] o_value // 选中的通道范围
);
  logic [3:0] decoded_source;

  conv_group_decode_select u_decode (
    .i_state(i_state), .i_q_nonzero(i_q_nonzero), .i_group_shape(i_group_shape),
    .i_prepared_valid(i_prepared_valid),
    .i_group_three(i_group_three), .i_q_before_limit(i_q_before_limit),
    .i_decode_match(i_decode_match), .o_select(decoded_source)
  );
  conv_group_range_choice u_choice (
    .i_configure(i_configure), .i_commit(i_commit), .i_decoded_source(decoded_source),
    .i_chunk_end(i_chunk_end), .o_select(o_select)
  );
  conv_stream_group_value #(.p_width(p_width)) u_value (
    .i_configure(i_configure), .i_commit(i_commit), .i_decoded_source(decoded_source),
    .i_chunk_end(i_chunk_end), .i_candidate(i_candidate), .o_value(o_value)
  );
endmodule

// --- conv_stream_request_context.sv ---
// Prepare the stream and next-row cache request qualifications.
module conv_stream_request_context (
  input wire i_zero_stream,
  input wire i_column_after,
  input wire i_active_after,
  input wire i_group_after,
  input wire i_word_boundary,
  input wire [5:0] i_row_condition,
  input wire [2:0] i_row_phase,
  input wire i_row_word_hit,
  output wire o_stream_eligible,
  output wire o_row_eligible,
  output wire o_row_context
);
  conv_stream_request_eligible u_stream (
    .i_zero_stream(i_zero_stream), .i_column_after(i_column_after),
    .i_active_after(i_active_after), .i_group_after(i_group_after),
    .i_word_boundary(i_word_boundary), .o_eligible(o_stream_eligible)
  );
  conv_stream_row_request_context u_row (
    .i_condition(i_row_condition), .i_phase(i_row_phase), .i_word_hit(i_row_word_hit),
    .o_eligible(o_row_eligible), .o_context(o_row_context)
  );
endmodule

// --- conv_stream_word_hits.sv ---
// Select reusable words for the next tap, row, and incoming descriptor.
module conv_stream_word_hits #(
  parameter bit p_register_descriptor = 1'b1
) (
  input wire i_wait, i_valid, i_forward, i_saved_aligned,
  input wire i_tap_live, i_tap_saved, i_tap_reference,
  input wire i_row_live, i_row_saved, i_row_reference,
  input wire [9:0] i_incoming_select,
  input wire [9:0][1:0] i_incoming_candidate,
  input wire i_response_forward, i_incoming_saved_valid,
  input wire i_incoming_word_forward, i_incoming_reference,
  output wire o_tap_hit, o_row_hit, o_incoming_hit
);
  conv_word_source_hit u_tap (
    .i_live(i_tap_live), .i_saved(i_tap_saved), .i_wait(i_wait), .i_valid(i_valid),
    .i_forward(i_forward), .i_saved_aligned(i_saved_aligned),
    .i_reference(i_tap_reference), .o_hit(o_tap_hit)
  );
  conv_word_source_hit u_row (
    .i_live(i_row_live), .i_saved(i_row_saved), .i_wait(i_wait), .i_valid(i_valid),
    .i_forward(i_forward), .i_saved_aligned(i_saved_aligned),
    .i_reference(i_row_reference), .o_hit(o_row_hit)
  );
  if (p_register_descriptor) begin : g_registered
    conv_incoming_word_hit #(.p_fold_saved_forward(1'b1)) u_incoming (
      .i_select(i_incoming_select), .i_candidate(i_incoming_candidate),
      .i_response_forward(i_response_forward), .i_saved_valid(i_incoming_saved_valid),
      .i_word_forward(i_incoming_word_forward), .i_reference(i_incoming_reference),
      .o_hit(o_incoming_hit)
    );
  end else begin : g_direct
    assign o_incoming_hit = i_incoming_reference;
  end
endmodule

// --- conv_stream_word_range.sv ---
// Prepare byte availability for each address source and select the running range.
module conv_stream_word_range #(
  parameter int p_word_shift = 3,
  parameter int p_bytes = 8
) (
  input wire [4:0][p_word_shift-1:0] i_source_low,
  input wire i_chunk_end, i_group_end, i_coordinate_valid,
  output wire [p_bytes-1:0][4:0] o_source_available,
  output wire [p_bytes-1:0] o_running_available
);
  logic [p_bytes-1:0] row_available, tap_available, step_available;
  for (genvar byte_index = 0; byte_index < p_bytes; byte_index++) begin : g_byte
    for (genvar source = 0; source < 5; source++) begin : g_source
      conv_word_byte_range #(.p_offset_width(p_word_shift), .p_word_bytes(p_bytes),
          .p_byte_index(byte_index)) u_range (
        .i_offset(i_source_low[source]), .o_available(o_source_available[byte_index][source])
      );
    end
    assign row_available[byte_index] = o_source_available[byte_index][1];
    assign tap_available[byte_index] = o_source_available[byte_index][2];
    assign step_available[byte_index] = o_source_available[byte_index][3];
  end
  conv_stream_word_select #(.p_bytes(p_bytes)) u_running_range (
    .i_chunk_end(i_chunk_end), .i_group_end(i_group_end), .i_coordinate_valid(i_coordinate_valid),
    .i_row(row_available), .i_tap(tap_available), .i_step(step_available), .o_available(o_running_available)
  );
endmodule

// --- conv_group_lane_range.sv ---
// 使用共用高位条件和短低位比较，确定一个固定通道是否处于剩余范围内。
module conv_group_lane_range #(
  parameter int unsigned p_width = 4,
  parameter int unsigned p_lane = 0
) (
  input wire i_high_nonzero, // 完整剩余数量的高位部分非零
  input wire [p_width-1:0] i_remaining, // 完整剩余数量的低位部分
  output wire o_allowed // 指定通道位于完整剩余范围内
);
  assign o_allowed = i_high_nonzero || p_width'(p_lane) < i_remaining;
endmodule

// --- conv_group_high_compare.sv ---
// 并行比较通道范围的高位部分，提供相等、加一相等和最高高位组标志。
module conv_group_high_compare #(
  parameter int unsigned p_width = 11
) (
  input wire [p_width-1:0] i_group, // 配置通道组大小的高位部分
  input wire [p_width-1:0] i_channel, // 当前通道坐标的高位部分
  output wire o_equal, // 两个高位部分相等
  output wire o_next_equal, // 通道高位加一后与配置高位相等
  output wire o_last // 通道高位全部为一
);
  localparam int p_groups = (p_width + 5) / 6;
  logic [p_groups-1:0] last_group;
  conv_descriptor_match #(.p_width(p_width), .p_preserve_groups(1'b1)) u_same (
    .i_a(i_group), .i_b(i_channel), .o_equal(o_equal)
  );
  conv_channel_increment_match #(.p_width(p_width)) u_next (
    .i_a(i_channel), .i_target(i_group), .o_equal(o_next_equal)
  );
  for (genvar group_index = 0; group_index < p_groups; group_index++) begin : g_last
    localparam int p_first = group_index * 6;
    localparam int p_bits = p_width - p_first < 6 ? p_width - p_first : 6;
    assign last_group[group_index] = &i_channel[p_first+:p_bits];
  end
  assign o_last = &last_group;
endmodule

// --- conv_group_decode_select.sv ---
// 按运行状态及归约起点选择已经完成的组范围解码结果。
module conv_group_decode_select (
  input wire conv_im2col_frontend_pkg::st_t i_state, // 当前前端运行状态
  input wire i_q_nonzero, // 当前归约起点非零
  input wire i_prepared_valid, // 已准备的通道位置有效
  input wire i_group_shape, // 通道组支持按二次幂直接解码
  input wire i_group_three, // 当前通道组大小为三
  input wire i_q_before_limit, // 归约起点处于三通道快速解码范围
  input wire i_decode_match, // 通用解码已经到达当前归约起点
  output wire [3:0] o_select // 零起点、二次幂、三通道及通用解码的选择位
);
  import conv_im2col_frontend_pkg::*;
  logic decode_write;
  logic [3:0] decode_select;
  always_comb begin
    decode_write = 1'b0;
    decode_select = 4'b1000;
    unique case (1'b1)
      i_state[$clog2(P_DECODE)], i_state[$clog2(P_START)], i_state[$clog2(P_WAIT)]: ;
      i_state[$clog2(Q_DECODE)]: begin
        if (i_prepared_valid) begin
          decode_write = 1'b1;
          decode_select = 4'b1000;
        end else if (!i_q_nonzero) begin
          decode_write = 1'b1;
          decode_select = 4'b0001;
        end else if (i_group_shape) begin
          decode_write = 1'b1;
          decode_select = 4'b0010;
        end else if (i_group_three && i_q_before_limit) begin
          decode_write = 1'b1;
          decode_select = 4'b0100;
        end
      end
      i_state[$clog2(Q_START)]: ;
      i_state[$clog2(Q_WAIT)]: if (i_decode_match) decode_write = 1'b1;
      default: ;
    endcase
  end
  assign o_select = {4{decode_write}} & decode_select;
endmodule

// --- conv_channel_range_compare.sv ---
// 合并通道组的高低位边界条件，生成当前通道的有效资格。
module conv_channel_range_compare #(
    parameter int unsigned p_width = 5,
    parameter int unsigned p_step = 1,
    parameter int unsigned p_lane = 0
) (
    input wire [p_width-1:0] i_remaining_low, // 剩余有效通道数量的低位部分
    input wire [p_width-1:0] i_channel_low, // 当前通道坐标的低位部分
    input wire i_remaining_borrow, // 剩余通道差值的借位标志
    input wire i_high_nonzero, // 剩余有效通道数量的高位非零标志
    input wire i_channel_high_last, // 当前通道所在高位组为最后一组
    output wire o_allowed // 当前通道位于允许访问的范围内
);
    logic outside_interval;
    logic channel_wrap_threshold;
    conv_channel_outside_interval #(.p_width(p_width), .p_step(p_step), .p_lane(p_lane)) u_interval (
        .i_remaining_low(i_remaining_low), .o_outside(outside_interval)
    );
    conv_channel_wrap_threshold #(.p_width(p_width), .p_step(p_step)) u_wrap (
        .i_channel_low(i_channel_low), .o_wrap(channel_wrap_threshold)
    );
    assign o_allowed = i_high_nonzero ||
        ((i_remaining_borrow && i_channel_high_last) !=
         (channel_wrap_threshold && i_channel_high_last)) || outside_interval;
endmodule

// --- conv_channel_outside_interval.sv ---
// 检查当前通道组内指定通道是否超出剩余有效通道区间。
module conv_channel_outside_interval #(
    parameter int unsigned p_width = 5,
    parameter int unsigned p_step = 1,
    parameter int unsigned p_lane = 0
) (
    input wire [p_width-1:0] i_remaining_low, // 剩余有效通道数量的低位部分
    output wire o_outside // 请求或通道超出有效范围
);
    logic before_step;
    if (p_step == 0) begin : g_same_channel
        assign before_step = 1'b0;
    end else begin : g_advance_channel
        assign before_step = i_remaining_low < p_width'(p_step);
    end
    assign o_outside = before_step || (i_remaining_low > p_width'(p_step+p_lane));
endmodule

// --- conv_channel_wrap_threshold.sv ---
// 检查通道组步进后低位坐标是否达到回绕边界。
module conv_channel_wrap_threshold #(
    parameter int unsigned p_width = 5,
    parameter int unsigned p_step = 1
) (
    input wire [p_width-1:0] i_channel_low, // 当前通道坐标的低位部分
    output wire o_wrap // 本次位置步进需要回绕
);
    if (p_step == 0) begin : g_same_channel
        assign o_wrap = 1'b0;
    end else begin : g_advance_channel
        assign o_wrap = i_channel_low > p_width'((1 << p_width)-p_step-1);
    end
endmodule

// --- conv_im2col_stream_position.sv ---
// 各字段的行推进及内核推进条件分别归并，避免与状态保存值串行计算。
module conv_im2col_stream_position (
  input wire i_chunk_end, // 当前传输到达输出行末。
  input wire i_row_last, // 当前输出行为描述符最后一行。
  input wire i_row_base_valid, // 下一行地址具有可用的增量计算起点。
  input wire i_geometry_tile, // 当前分块使用几何预测。
  input wire i_row_coordinate_valid, // 下一行坐标具有可用的增量计算起点。
  input wire i_past_active, // 当前列已越过有效输出范围。
  input wire i_active_after, // 当前传输之后仍有有效输出列。
  input wire i_group_end, // 当前传输到达通道组末尾。
  input wire i_coordinate_address_valid, // 当前坐标及地址可直接推进。
  output wire o_row_coordinate, // 推进下一行坐标的写入资格。
  output wire o_row_data, // 推进下一行像素和地址的写入资格。
  output wire o_tap_coordinate, // 推进下一核位置坐标的写入资格。
  output wire o_tap_data // 推进下一核位置像素和地址的写入资格。
);

  logic o_row_coordinate_int;
  logic o_row_data_int;
  logic o_tap_coordinate_int;
  logic o_tap_data_int;
  always_comb begin
    o_row_coordinate_int = 1'b0;
    o_row_data_int = 1'b0;
    o_tap_coordinate_int = 1'b0;
    o_tap_data_int = 1'b0;
    o_row_coordinate_int = i_chunk_end && !i_row_last &&
        ((i_row_base_valid && !i_geometry_tile) || i_row_coordinate_valid);
    o_row_data_int = i_chunk_end && !i_row_last && i_row_base_valid && !i_geometry_tile;
    o_tap_coordinate_int = !i_chunk_end && !i_past_active && i_active_after && i_group_end;
    o_tap_data_int = !i_chunk_end && !i_past_active && i_active_after &&
        i_group_end && i_coordinate_address_valid;

  end

  assign o_row_coordinate = o_row_coordinate_int;
  assign o_row_data = o_row_data_int;
  assign o_tap_coordinate = o_tap_coordinate_int;
  assign o_tap_data = o_tap_data_int;
endmodule

// --- conv_im2col_chunk_end_select.sv ---
// 字内覆盖和补零覆盖均提前完成，格式选择保留条件表达式的四态语义。
module conv_im2col_chunk_end_select (
  input wire i_first_column_allowed, // 本次输出的首通道位于有效列范围内
  input wire i_word_output, // 当前输出使用缓存数据字
  input wire i_input_s16, // 输入样本采用十六位格式
  input wire [2:0] i_format_end, // 两种样本格式及补零输出的末列标志
  output wire o_end // 当前选择到达范围末尾
);
  logic padding_end;
  assign padding_end = !i_word_output && i_format_end[2];
  assign o_end = !i_first_column_allowed ||
      (i_input_s16 ? (i_format_end[1] || padding_end) : (i_format_end[0] || padding_end));
endmodule

// --- conv_im2col_chunk_lane.sv ---
// 每条通道的末列资格只使用该通道的范围和运行标志。
module conv_im2col_chunk_lane #(
  parameter bit p_narrow_lane = 1'b1
) (
  input wire i_narrow_output, // 输出受总线窄通道范围限制
  input wire i_column_allowed, // 当前通道位于有效列范围内
  input wire i_next_column_allowed, // 下一通道位于有效列范围内
  input wire i_past_active, // 当前输出已经越过有效归约范围
  input wire i_group_allowed, // 当前通道位于通道组范围内
  input wire i_active_allowed, // 当前通道位于有效归约范围内
  output wire o_end // 当前选择到达范围末尾
);
  assign o_end = (!i_narrow_output || p_narrow_lane) && i_column_allowed && !i_next_column_allowed &&
      (i_past_active || (i_group_allowed && i_active_allowed));
endmodule

// --- conv_im2col_request_control.sv ---
// 描述符、当前读取和输出推进并行决定请求资格，末端统一归并。
module conv_im2col_request_control #(
  parameter int p_size = 16,
  parameter int p_rw = $clog2(p_size+1),
  parameter bit p_register_descriptor = 1'b0,
  parameter bit p_preview_registered = 1'b0
) (
  input wire i_tile_valid, // 输入分块描述符有效
  input wire i_tile_ready, // 当前周期允许接收分块
  input wire i_incoming_fast, // 输入描述符可复用已准备的上下文
  input wire i_incoming_padding, // 输入描述符的首个位置需要填充
  input wire i_incoming_word_hit, // 输入描述符命中可直接使用的数据字
  input wire [p_rw-1:0] i_tile_rows, // 输入分块的有效行数
  input wire [p_rw-1:0] i_tile_cols, // 输入分块的有效列数
  input wire i_tile_q_before_end, // 输入归约起点小于归约长度
  input wire i_tile_rows_in_range, // 输入分块的全部行处于空间范围内
  input wire i_fetch, // 运行状态要求读取当前数据字
  input wire i_current_word_hit, // 当前运行地址命中保存的数据字
  input wire i_wr_valid, // 输出数据有效
  input wire i_wr_ready, // 下游允许接收输出
  input wire i_stream_request_eligible, // 流式推进具备读取资格
  input wire i_row_request_eligible, // 下一行推进具备读取资格
  input wire i_tap_selected, // 选择下一卷积核读取请求
  output wire o_cache_req_valid // 当前缓存读取请求有效
);
  logic descriptor_data_ready;
  logic fetch_request;
  logic output_request;
  logic descriptor_eligible;

  conv_im2col_descriptor_request #(
    .p_size(p_size), .p_rw(p_rw), .p_register_descriptor(p_register_descriptor),
    .p_preview_registered(p_preview_registered)
  ) u_descriptor_request (
    .i_tile_valid(1'b1), .i_tile_ready(1'b1), .i_incoming_fast(1'b1),
    .i_tile_rows(i_tile_rows), .i_tile_cols(i_tile_cols),
    .i_tile_q_before_end(i_tile_q_before_end), .i_tile_rows_in_range(i_tile_rows_in_range),
    .o_eligible(descriptor_eligible)
  );
  // 地址范围独立准备，接收能力和快速描述符许可直接参与最后六输入归并。
  assign descriptor_data_ready = i_tile_valid && !i_incoming_padding && !i_incoming_word_hit;
  assign fetch_request = i_fetch && !i_current_word_hit;
  assign output_request = i_wr_valid && i_wr_ready &&
      (i_stream_request_eligible || i_row_request_eligible || i_tap_selected);
  assign o_cache_req_valid =
      (i_tile_ready && i_incoming_fast && descriptor_data_ready && descriptor_eligible) ||
      fetch_request || output_request;
endmodule

// --- conv_im2col_sample_offsets.sv ---
// 各通道保留独立的九位模加结果，组合模块共用同一输入偏移。
module conv_im2col_sample_offsets #(
  parameter int unsigned p_lanes = 8
) (
  input wire [p_lanes-1:0][7:0] i_data, // 各通道的八位有符号输入样本
  input wire [8:0] i_offset, // 各样本共用的九位模加偏移
  output wire [p_lanes-1:0][8:0] o_sum // 完整宽度的模加结果
);
  //! 3. 输出生成
  //! ------------------

  for (genvar lane = 0; lane < p_lanes; lane++) begin : g_lane
    assign o_sum[lane] = {i_data[lane][7], i_data[lane]} + i_offset;
  end
endmodule

// --- conv_stream_row_request.sv ---
// 下一行读取只依赖本行结束、行起点和数据字是否可直接使用。
module conv_stream_row_request (
  input wire i_selected, // 当前选择下一行推进。
  input wire i_last, // 当前输出为分块最后一行。
  input wire i_base_valid, // 行起点上下文有效。
  input wire i_geometry, // 当前采用独立几何准备。
  input wire i_padding, // 下一行位置需要填充。
  input wire i_word_hit, // 下一行命中可直接使用的数据字。
  output wire o_request // 下一行需要请求缓存读取。
);
  assign o_request = i_selected && !i_last && i_base_valid && !i_geometry &&
      !i_padding && !i_word_hit;
endmodule

// --- conv_stream_tap_request.sv ---
// 下一卷积核读取同时检查坐标、填充、数据命中和提前准备资格。
module conv_stream_tap_request (
  input wire i_selected, // 当前选择下一卷积核位置。
  input wire i_address_valid, // 当前坐标及地址上下文有效。
  input wire i_next_padding, // 下一卷积核位置需要填充。
  input wire i_word_equal, // 下一位置与已保存数据字相同。
  input wire i_padding, // 当前输入位置需要填充。
  input wire i_context, // 下一位置已有有效读取上下文。
  input wire i_l0_hit, // 下一卷积核位置命中本地 L0 字缓冲。
  output wire o_request // 下一卷积核位置需要请求缓存读取。
);
  assign o_request = i_selected && i_address_valid && !i_next_padding &&
      !i_l0_hit && (!i_word_equal || i_padding) && i_context;
endmodule

// --- conv_stream_column_request.sv ---
// 组内读取在有效位置跨越数据字边界时发出请求。
module conv_stream_column_request (
  input wire i_selected, // 当前选择组内连续推进。
  input wire i_padding, // 当前输入位置需要填充。
  input wire i_boundary, // 推进跨越数据字边界。
  input wire i_eligible, // 当前流式推进具备读取资格。
  output wire o_request // 组内下一位置需要请求缓存读取。
);
  assign o_request = i_selected && !i_padding && i_boundary && i_eligible;
endmodule

// --- conv_tile_group_low.sv ---
module conv_tile_group_low #(
  parameter int unsigned p_width = 5,
  parameter int unsigned p_size = 16
) (
  input wire [p_width-1:0] i_group,
  input wire [p_width-1:0] i_first,
  input wire [p_width-1:0] i_columns,
  output wire o_borrow,
  output wire o_less,
  output wire o_default_allows
);
  logic [p_width-1:0] remaining_low;
  assign remaining_low    = i_group - i_first;
  assign o_borrow         = (i_group < i_first);
  assign o_less           = (remaining_low < i_columns);
  assign o_default_allows = (|i_columns) || (p_width'(p_size) <= remaining_low);
endmodule

// --- conv_tile_group_range_result.sv ---
// 高段、低段和默认列数资格均已完成，六个位条件直接给出组范围。
module conv_tile_group_range_result (
  input wire i_high_before, // 起始通道高段小于组宽高段
  input wire i_high_equal, // 起始通道高段等于组宽高段
  input wire i_high_next_equal, // 起始通道高段加一后等于组宽高段
  input wire i_low_borrow, // 低段减法产生借位
  input wire i_low_less, // 低段差值小于输入列数
  input wire i_default_allows, // 默认列数允许本次范围选择
  output wire o_fits // 输入分块全部处于通道组范围内
);
  assign o_fits =
      (i_high_before && (!i_low_borrow || !i_high_next_equal || (!i_low_less && i_default_allows))) ||
      (i_high_equal && !i_low_borrow && !i_low_less && i_default_allows);
endmodule

// --- conv_im2col_descriptor_request.sv ---
// 描述符形状和接收资格提前归并，命中位直接进入最后的请求选择。
module conv_im2col_descriptor_request #(
  parameter int p_size = 16,
  parameter int p_rw = $clog2(p_size+1),
  parameter bit p_register_descriptor = 1'b0,
  parameter bit p_preview_registered = 1'b0
) (
  input wire i_tile_valid, // 输入分块描述符有效
  input wire i_tile_ready, // 当前周期允许接收分块
  input wire i_incoming_fast, // 输入描述符可复用已准备的上下文
  input wire [p_rw-1:0] i_tile_rows, // 输入分块的有效行数
  input wire [p_rw-1:0] i_tile_cols, // 输入分块的有效列数
  input wire i_tile_q_before_end, // 输入归约起点小于归约长度
  input wire i_tile_rows_in_range, // 输入分块的全部行处于空间范围内
  output wire o_eligible // 输入描述符具备快速读取资格
);
  logic shape_eligible;
  logic capture_eligible;

  assign shape_eligible = i_tile_rows != 0 &&
      32'(i_tile_rows) <= p_size && 32'(i_tile_cols) <= p_size;
  assign capture_eligible = (!p_register_descriptor || p_preview_registered) &&
      i_tile_valid && i_tile_ready && i_incoming_fast;
  // 行范围与归约范围晚于形状检查到达，二者直接参与末级四输入归并。
  assign o_eligible = capture_eligible && shape_eligible &&
      i_tile_q_before_end && i_tile_rows_in_range;
endmodule

// --- conv_incoming_word_hit.sv ---
// 各描述符来源先计算保存字和返回字的复用资格，再用完整来源选择位归并命中结果。
module conv_incoming_word_hit #(
  parameter bit p_fold_saved_forward = 1'b0 // 将保存字转发与当前响应来源在同级合并
) (
  input wire [9:0] i_select, // 当前描述符的十个互斥来源选择位
  input wire [9:0][1:0] i_candidate, // 每个来源与保存字及运行字的匹配结果
  input wire i_response_forward, // 当前操作直接采用缓存返回数据
  input wire i_saved_valid, // 保存的数据字有效且字节地址满足数据字边界
  input wire i_word_forward, // 保存字使用已提交描述符对应的运行字标签
  input wire i_reference, // 完整条件表达式对应的四态命中结果
  output wire o_hit // 描述符首数据字可以直接复用
);

  logic o_hit_int;
  logic [9:0] candidate_hit;
  logic selected_hit;
  logic saved_forward;
  assign saved_forward = p_fold_saved_forward && i_word_forward;
  for (genvar candidate = 0; candidate < 10; candidate++) begin : g_candidate
    assign candidate_hit[candidate] = i_response_forward ? i_candidate[candidate][1] :
        i_saved_valid && (saved_forward ? i_candidate[candidate][1] : i_candidate[candidate][0]);
  end
  onehot_mux #(.p_choices(10), .p_width(1), .p_preserve_groups(1'b1)) u_select (
    .i_select(i_select), .i_data(candidate_hit), .o_data(selected_hit)
  );
  // 未知字段沿用完整条件表达式，已知字段只经过分组来源选择。
  always_comb begin
    o_hit_int = i_reference;
    o_hit_int = selected_hit;
  end

  assign o_hit = o_hit_int;
endmodule

// --- conv_tile_remaining_range.sv ---
module conv_tile_remaining_range #(
  parameter int unsigned p_width = 5,
  parameter int unsigned p_size = 16
) (
  input wire [16:0] i_remaining,
  input wire [p_width-1:0] i_columns,
  output wire o_fits
);
  logic [p_width-1:0] eff_cols;
  assign eff_cols = (i_columns == '0) ? p_width'(p_size) : i_columns;
  if (p_width < 16) begin : g_split_cmp
    logic rem_high_nonzero;
    assign rem_high_nonzero = |i_remaining[15:p_width];
    assign o_fits = !i_remaining[16] && (rem_high_nonzero || (eff_cols <= i_remaining[p_width-1:0]));
  end else begin : g_full_cmp
    assign o_fits = !i_remaining[16] && (17'(eff_cols) <= i_remaining);
  end
endmodule

// --- conv_word_source_hit.sv ---
// 运行返回、描述符转发和保存字分别提供命中来源，完整资格在末级合并。
module conv_word_source_hit (
  input wire i_live, // 当前运行字与目标读取地址匹配
  input wire i_saved, // 保存字标签与目标读取地址匹配
  input wire i_wait, // 当前操作直接使用缓存响应
  input wire i_valid, // 保存的数据字或描述符转发数据有效
  input wire i_forward, // 当前描述符使用运行地址对应的数据字
  input wire i_saved_aligned, // 保存字地址位于完整数据字边界
  input wire i_reference, // 完整条件表达式的四态匹配结果
  output wire o_hit // 所选数据来源能够供给目标读取位置
);

  logic o_hit_int;
  always_comb begin
    o_hit_int = i_reference;
    o_hit_int = i_wait ? i_live :
              i_valid && (i_forward ? i_live : (i_saved_aligned && i_saved));
  end

  assign o_hit = o_hit_int;
endmodule

`default_nettype wire
