`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/geometry/conv_output_width_nonzero.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 并行检查三个输出宽度分组，将各组的零值结果归并为完整非零标志。
module conv_output_width_nonzero (
  input wire [15:0] i_width, // 输出图像的完整十六位宽度
  output wire o_nonzero // 输出宽度至少包含一个有效置位
);
  logic [2:0] group_zero;
  for (genvar group = 0; group < 3; group++) begin : g_width
    localparam int p_first = 6*group;
    localparam int p_bits = group == 2 ? 4 : 6;
    zero_reduce #(.p_width(p_bits)) u_zero (
      .i_value(i_width[p_first+:p_bits]), .o_zero(group_zero[group])
    );
  end
  assign o_nonzero = !(&group_zero);
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/geometry/conv_im2col_geometry_helpers.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// Consolidated single-caller domain helper modules (5 modules).

// --- conv_history_row_increment.sv ---
module conv_history_row_increment (
  input wire [15:0] i_row,
  output wire [16:0] o_row,
  output wire o_carry
);
  assign o_row   = {1'b0, i_row} + 17'd1;
  assign o_carry = 1'b0;
endmodule

// --- conv_stream_epoch_sum.sv ---
// 按独热步长选择累加当前通道与配置偏移，输出十八位通道索引。
module conv_stream_epoch_sum #(
  parameter int p_lanes = 8,
  parameter bit p_preserve_low_output = 1'b1,
  localparam int p_low_width = p_lanes > 1 ? $clog2(p_lanes+1) : 1
) (
  input wire [15:0] i_offset,
  input wire [17:0] i_channel,
  input wire [p_lanes:0] i_selected,
  output wire [17:0] o_sum
);

  logic [17:0] o_sum_int;
  logic unused_preserve_low;
  assign unused_preserve_low = p_preserve_low_output;
  logic [p_low_width-1:0] step_val;
  logic any_selected;
  always_comb begin
    step_val = '0;
    any_selected = 1'b0;
    for (int step = 0; step <= p_lanes; step++) begin
      if (i_selected[step]) begin
        step_val = p_low_width'(step);
        any_selected = 1'b1;
      end
    end
    o_sum_int = any_selected ? ({2'b0, i_offset} + i_channel + 18'(step_val)) : 18'd0;
  end

  assign o_sum = o_sum_int;
endmodule

// --- conv_group_base_address.sv ---
// 将输入基址、像素通道乘积和组内偏移压缩为两个加数，计算完整三十二位组基址。
module conv_group_base_address (
  input wire [31:0] i_input_base, // 输入张量的字节基址
  input wire [31:0] i_channel_product, // 当前像素与通道数量的模乘积
  input wire [15:0] i_group_offset, // 当前通道组的元素偏移
  input wire i_input_s16, // 每个输入元素占用两个字节
  output wire [31:0] o_address // 按三十二位地址范围回绕的组基址
);

  logic [31:0] o_address_int;
  logic [31:0] product_bytes, group_bytes;
  logic [31:0] sum_bits, carry_bits, prepared_address;

  // 元素大小分别作用于两个偏移，逐位压缩不依赖低位进位传播。
  assign product_bytes = i_channel_product << i_input_s16;
  assign group_bytes = {16'd0, i_group_offset} << i_input_s16;
  assign sum_bits = i_input_base ^ product_bytes ^ group_bytes;
  assign carry_bits = ((i_input_base & product_bytes) |
      (i_input_base & group_bytes) | (product_bytes & group_bytes)) << 1;
  conv_full_address_add u_sum (
    .i_a(sum_bits), .i_b(carry_bits), .o_sum(prepared_address)
  );

  // 未知输入保留完整定宽算术的传播，确定输入只经过一次完整进位计算。
  always_comb begin
    o_address_int = i_input_base + ((i_channel_product + 32'(i_group_offset)) << i_input_s16);
    o_address_int = prepared_address;
  end

  assign o_address = o_address_int;
endmodule

// --- conv_history_wrap_select.sv ---
// 结合历史列坐标和完整和值比较，生成历史空间位置的回绕条件。
module conv_history_wrap_select (
  input wire i_width_nonzero, // 输出图像宽度非零
  input wire i_sum_last_equal, // 步进后的坐标等于历史末列坐标
  input wire i_last_after, // 当前比较结果位于历史末列之后
  input wire i_sum_wrap_equal, // 步进后的坐标等于回绕目标坐标
  input wire i_last_col_high, // 历史末列位于当前低位块的上方
  input wire i_wrap_after, // 当前比较结果位于回绕目标之后
  output wire o_wrap // 本次位置步进需要回绕
);
  assign o_wrap = i_width_nonzero &&
      ((i_sum_last_equal && !i_last_after) ||
       (i_sum_wrap_equal && (!i_last_col_high || i_wrap_after)));
endmodule

// --- conv_im2col_wrap_update_select.sv ---
// 配置、描述符和流传输按既有优先级选择已准备的回绕字段。
module conv_im2col_wrap_update_select (
  input wire i_configuration, // 当前周期接收新配置。
  input wire i_commit, // 当前周期接收描述符。
  input wire i_descriptor_check, // 当前状态检查已保存描述符。
  input wire i_stream_error, // 运行请求返回错误。
  input wire i_stream_accept, // 当前运行输出被接收。
  input wire i_running, // 当前状态属于数据输出阶段。
  input wire [3:0][5:0] i_candidate, // 配置、描述符、输出推进和解码的写入与回绕候选。
  output wire [2:0] o_write, // 输出行、当前核位置和初始核位置的写入资格。
  output wire [2:0] o_value // 对应三个字段的回绕值。
);

  logic [2:0] o_value_int;
  logic [2:0] o_write_int;
  always_comb begin
    {o_write_int, o_value_int} = '0;
    case (1'b1)
      i_configuration: {o_write_int, o_value_int} = i_candidate[0];
      i_commit: {o_write_int, o_value_int} = i_candidate[1];
      i_descriptor_check: {o_write_int, o_value_int} = '0;
      i_stream_error: {o_write_int, o_value_int} = '0;
      i_stream_accept: {o_write_int, o_value_int} = i_candidate[2];
      (!i_commit && i_running): {o_write_int, o_value_int} = '0;
      default: {o_write_int, o_value_int} = i_candidate[3];
    endcase
  end

  assign o_value = o_value_int;
  assign o_write = o_write_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/geometry/conv_im2col_wrap_state.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 为配置、描述符和运行操作准备回绕候选，并保存三个位置对应的回绕标志。
module conv_im2col_wrap_state (
  input wire clk, // 回绕状态寄存器的工作时钟。
  input wire rst_n, // 低有效异步复位。
  input wire i_cfg_valid, // 新卷积配置有效。
  input wire i_cfg_ready, // 新卷积配置可被接收。
  input wire conv_im2col_frontend_pkg::st_t i_state, // 当前运行状态。
  input wire i_tile_commit, // 当前周期接收分块描述符。
  input wire i_descriptor_invalid, // 待接收描述符参数无效。
  input wire i_descriptor_fast, // 待接收描述符具有快速路径数据。
  input wire i_position_update, // 待接收描述符需要更新输出位置。
  input wire i_stream_error, // 当前运行请求返回错误。
  input wire i_stream_accept, // 当前运行输出被接收。
  input wire i_chunk_end, // 当前传输到达输出行末。
  input wire i_row_last, // 当前输出行为分块最后一行。
  input wire i_past_active, // 当前列已经越过有效输出范围。
  input wire i_active_after, // 当前传输之后仍有有效输出列。
  input wire i_group_end, // 当前传输到达通道组末尾。
  input wire i_row_wrap, // 输出位置沿列推进时换行。
  input wire i_tap_wrap, // 卷积核位置沿列推进时换行。
  input wire i_fast_position_valid, // 输出位置快速解码结果有效。
  input wire i_prepared_reduction_valid, // 已完成的通道和卷积核坐标准备有效。
  input wire [31:0] i_decode_index, // 通用除法解码的当前计数。
  input wire [31:0] i_position, // 分块起始输出位置。
  input wire [31:0] i_tap, // 分块初始卷积核位置。
  input wire i_kernel_shape_valid, // 卷积核宽度支持位移解码。
  input wire [15:0] i_kernel_width, // 卷积核列数。
  input wire [5:0] i_row_candidate, // 配置、描述符和解码得到的输出行回绕候选。
  input wire [8:0] i_tap_candidate, // 配置、描述符和解码得到的卷积核回绕候选。
  output wire [2:0] o_wrap // 输出行、当前核位置和初始核位置的回绕标志。
);
  import conv_im2col_frontend_pkg::*;

  logic [2:0] o_wrap_int;
  logic [3:0][5:0] wrap_update_candidate;
  logic [2:0] wrap_write;
  logic [2:0] wrap_value;
  logic wrap_cfg_fire;
  logic wrap_descriptor_check;
  logic wrap_running_state;

  logic decode_position_equal, decode_tap_equal;
  // 位置和核索引的完整匹配并行归并，回绕选择只读取一位结果。
  conv_descriptor_match #(.p_width(32), .p_preserve_groups(1'b1)) u_decode_position_match (
    .i_a(i_decode_index), .i_b(i_position), .o_equal(decode_position_equal)
  );
  conv_descriptor_match #(.p_width(32), .p_preserve_groups(1'b1)) u_decode_tap_match (
    .i_a(i_decode_index), .i_b(i_tap), .o_equal(decode_tap_equal)
  );
  // 各运行来源先准备回绕值与写入资格，接收事件只选择完整结果。
  assign wrap_cfg_fire = i_cfg_valid && i_cfg_ready;
  assign wrap_descriptor_check = i_state[$clog2(DESCRIPTOR_CHECK)];
  assign wrap_running_state = i_state[$clog2(WAIT_WORD)] || i_state[$clog2(STREAM)] || i_state[$clog2(ZERO_STREAM)];
  always_comb begin
    wrap_update_candidate[0] = {3'b111, i_tap_candidate[1], i_tap_candidate[0], i_row_candidate[0]};
    wrap_update_candidate[1] = '0;
    if (i_descriptor_invalid) begin
    end else if (i_descriptor_fast) begin
      wrap_update_candidate[1][5:4] = 2'b11;
      wrap_update_candidate[1][2:1] = {2{i_tap_candidate[2]}};
      if (i_position_update) begin
        wrap_update_candidate[1][3] = 1'b1;
        wrap_update_candidate[1][0] = i_row_candidate[1];
      end
    end
    wrap_update_candidate[2] = '0;
    if (i_chunk_end) begin
      if (i_row_last) begin
      end else begin
        wrap_update_candidate[2][4:3] = 2'b11;
        wrap_update_candidate[2][1] = i_tap_candidate[3];
        if (i_row_wrap) wrap_update_candidate[2][0] = i_row_candidate[2];
        else wrap_update_candidate[2][0] = i_row_candidate[3];
      end
    end else if (i_past_active || !i_active_after) begin
    end else if (i_group_end) begin
      wrap_update_candidate[2][4] = 1'b1;
      if (i_tap_wrap) wrap_update_candidate[2][1] = i_tap_candidate[4];
      else wrap_update_candidate[2][1] = i_tap_candidate[5];
    end
    wrap_update_candidate[3] = '0;
    case (1'b1)
      i_state[$clog2(P_HISTORY)]: ;
      i_state[$clog2(P_DECODE)]: if (i_fast_position_valid) begin
        wrap_update_candidate[3][3] = 1'b1;
        wrap_update_candidate[3][0] = i_row_candidate[4];
      end
      i_state[$clog2(P_START)]: ;
      i_state[$clog2(P_WAIT)]: if (decode_position_equal) begin
        wrap_update_candidate[3][3] = 1'b1;
        wrap_update_candidate[3][0] = i_row_candidate[5];
      end
      i_state[$clog2(Q_DECODE)]: ;
      i_state[$clog2(Q_START)]: ;
      i_state[$clog2(Q_WAIT)]: ;
      i_state[$clog2(K_DECODE)]: begin
        if (i_prepared_reduction_valid) begin
          wrap_update_candidate[3][5:4] = 2'b11;
          wrap_update_candidate[3][2:1] = {2{i_tap_candidate[8]}};
        end else if (i_kernel_shape_valid) begin
          wrap_update_candidate[3][5:4] = 2'b11;
          wrap_update_candidate[3][2:1] = {2{i_tap_candidate[6]}};
        end else if (i_kernel_width == 16'd3 && i_tap < 32'd9) begin
          wrap_update_candidate[3][5:4] = 2'b11;
          wrap_update_candidate[3][2:1] = {2{i_tap_candidate[7]}};
        end
      end
      i_state[$clog2(K_START)]: ;
      i_state[$clog2(K_WAIT)]: if (decode_tap_equal) begin
        wrap_update_candidate[3][5:4] = 2'b11;
        wrap_update_candidate[3][2:1] = {2{i_tap_candidate[8]}};
      end
      default: ;
    endcase
  end
  conv_im2col_wrap_update_select u_wrap_update (
    .i_configuration(wrap_cfg_fire), .i_commit(i_tile_commit),
    .i_descriptor_check(wrap_descriptor_check), .i_stream_error(i_stream_error),
    .i_stream_accept(i_stream_accept), .i_running(wrap_running_state),
    .i_candidate(wrap_update_candidate), .o_write(wrap_write), .o_value(wrap_value)
  );

  // 输出行和卷积核回绕标志保持原有写入边沿与配置优先级。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      o_wrap_int[0] <= 1'b0;
      o_wrap_int[1] <= 1'b0;
      o_wrap_int[2] <= 1'b0;
    end else begin
      if (wrap_write[0]) o_wrap_int[0] <= wrap_value[0];
      if (wrap_write[1]) o_wrap_int[1] <= wrap_value[1];
      if (wrap_write[2]) o_wrap_int[2] <= wrap_value[2];
    end
  end


  assign o_wrap = o_wrap_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/prepare/coordinate_prepare_transaction.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 保存一个坐标准备请求，并在完整描述符与配置一致时提供结果。
module coordinate_prepare_transaction #(
  parameter int p_count_width = 32,
  parameter int p_slot_width = 32
) (
  input wire i_clk, // 工作时钟
  input wire i_rst_n, // 低有效异步复位
  input wire i_clear, // 配置切换或错误时清除准备请求
  input wire i_cancel, // 取消当前准备请求
  input wire i_hint_valid, // 提前位置候选有效
  output wire o_hint_ready, // 可以接收新的提前候选
  output wire o_hint_ready_early, // 不包含取消条件的提前接收资格
  output wire o_active, // 已保存一个候选
  output wire o_bound, // 已保存候选的完整字段
  output wire [31:0] o_active_p0, // 已保存候选的输出位置
  output wire [31:0] o_active_q0, // 已保存候选的通道位置
  input wire [31:0] i_hint_id, // 提前候选的标识
  input wire [31:0] i_hint_config, // 提前候选的配置标识
  input wire [31:0] i_hint_p0, // 提前候选的输出位置
  input wire [31:0] i_hint_q0, // 提前候选的通道位置
  input wire [15:0] i_output_width, // 配置中的输出宽度
  input wire [15:0] i_group_channels, // 配置中的通道组大小
  input wire [15:0] i_kernel_width, // 配置中的卷积核宽度
  input wire i_final_valid, // 完整候选描述符有效
  output wire o_final_ready, // 可以接收完整候选描述符
  input wire [31:0] i_final_id, // 完整候选的标识
  input wire [31:0] i_final_config, // 完整候选的配置标识
  input wire [191:0] i_final_fields, // 依次保存 p0、q0、行数、列数、组号和槽号
  input wire i_commit_valid, // 正式描述符被接收
  input wire [31:0] i_commit_id, // 正式描述符的标识
  input wire [31:0] i_commit_config, // 正式描述符的配置标识
  input wire [191:0] i_commit_fields, // 正式描述符的完整字段
  output wire o_hit, // 当前正式描述符可使用准备好的坐标
  output wire o_position_hit, // 当前正式描述符可使用输出位置
  output wire o_reduction_hit, // 当前正式描述符可使用通道和卷积核位置
  output wire [31:0] o_output_y, // 输出行坐标
  output wire [15:0] o_output_x, // 输出列坐标
  output wire [31:0] o_kernel_y, // 卷积核行坐标
  output wire [15:0] o_kernel_x, // 卷积核列坐标
  output wire [31:0] o_tap, // 卷积核位置的线性序号
  output wire [15:0] o_channel // 通道组内的位置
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

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/prepare/parallel_position_prepare.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 在候选分块等待期间计算输出空间位置，结果与完整候选标识及配置绑定。
module parallel_position_prepare #(
  parameter int p_key_width = 128
) (
  input wire i_clk, // 工作时钟
  input wire i_rst_n, // 低有效异步复位
  input wire i_clear, // 配置变化或错误时清除准备结果
  input wire i_candidate_valid, // 当前候选描述符有效
  input wire [p_key_width-1:0] i_candidate_key, // 包含位置、通道、行列、组和槽的候选标识
  input wire [31:0] i_position, // 分块第一个输出位置
  input wire [15:0] i_output_width, // 当前配置的输出宽度
  output wire o_ready, // 当前候选的结果已经准备完成
  output wire [31:0] o_output_y, // 输出行坐标
  output wire [15:0] o_output_x, // 输出列坐标
  output wire o_busy // 正在计算候选位置
);
  logic [p_key_width-1:0] key_q;
  logic [15:0] remainder_q;
  logic [31:0] dividend_q;
  logic [5:0] count_q;
  logic valid_q, busy_q, same_candidate;
  logic [16:0] trial, difference;
  logic [31:0] next_dividend;
  logic [15:0] next_remainder;

  assign same_candidate = i_candidate_valid && i_candidate_key == key_q;
  assign trial = {remainder_q, dividend_q[31]};
  assign difference = trial - {1'b0, i_output_width};
  assign next_dividend = {dividend_q[30:0], !difference[16]};
  assign next_remainder = difference[16] ? trial[15:0] : difference[15:0];
  assign o_ready = valid_q && same_candidate;
  assign o_output_y = dividend_q;
  assign o_output_x = remainder_q;
  assign o_busy = busy_q;

  // 候选发生变化时重新保存身份并开始计算；失效结果不会被使用。
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) begin
      valid_q <= 1'b0;
      busy_q <= 1'b0;
      count_q <= '0;
      key_q <= '0;
      remainder_q <= '0;
      dividend_q <= '0;
    end else if (i_clear || !i_candidate_valid) begin
      valid_q <= 1'b0;
      busy_q <= 1'b0;
    end else if (!same_candidate || (!busy_q && !valid_q)) begin
      key_q <= i_candidate_key;
      remainder_q <= '0;
      dividend_q <= i_position;
      count_q <= '0;
      valid_q <= 1'b0;
      busy_q <= i_output_width != 0;
    end else if (busy_q) begin
      dividend_q <= next_dividend;
      remainder_q <= next_remainder;
      if (count_q == 6'd31) begin
        valid_q <= 1'b1;
        busy_q <= 1'b0;
      end else count_q <= count_q + 1'b1;
    end
  end
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/prepare/parallel_reduction_prepare.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 为候选分块并行准备通道和卷积核坐标，结果随候选标识失效。
module parallel_reduction_prepare #(
  parameter int p_key_width = 128
) (
  input wire i_clk, // 工作时钟
  input wire i_rst_n, // 低有效异步复位
  input wire i_clear, // 配置变化或错误时清除准备结果
  input wire i_candidate_valid, // 当前候选描述符有效
  input wire [p_key_width-1:0] i_candidate_key, // 包含位置、通道、行列、组和槽的候选标识
  input wire [31:0] i_reduction, // 分块第一个通道位置
  input wire [15:0] i_group_channels, // 当前通道组的通道数量
  input wire [15:0] i_kernel_width, // 当前卷积核的列数
  output wire o_ready, // 当前候选的坐标准备完成
  output wire [31:0] o_kernel_y, // 卷积核行坐标
  output wire [15:0] o_kernel_x, // 卷积核列坐标
  output wire [31:0] o_tap, // 卷积核位置的线性序号
  output wire [15:0] o_channel, // 通道组内的通道位置
  output wire o_busy // 位置计算正在进行
);
  logic tag_valid, kernel_phase, divider_ready, divider_busy, same_candidate, next_phase;
  logic [p_key_width-1:0] key_q;
  logic [31:0] tap_q, divider_quotient;
  logic [15:0] channel_q, divider_remainder;

  assign same_candidate = tag_valid && i_candidate_valid && i_candidate_key == key_q;
  assign next_phase = same_candidate && !kernel_phase && divider_ready;
  // 先计算通道余数，再复用同一个除法器计算卷积核行列。
  parallel_position_prepare #(.p_key_width(p_key_width)) u_divider (
    .i_clk(i_clk), .i_rst_n(i_rst_n), .i_clear(i_clear || !same_candidate || next_phase),
    .i_candidate_valid(same_candidate), .i_candidate_key(i_candidate_key),
    .i_position(kernel_phase ? tap_q : i_reduction),
    .i_output_width(kernel_phase ? i_kernel_width : i_group_channels),
    .o_ready(divider_ready), .o_output_y(divider_quotient), .o_output_x(divider_remainder),
    .o_busy(divider_busy)
  );
  assign o_ready = same_candidate && kernel_phase && divider_ready;
  assign o_kernel_y = divider_quotient;
  assign o_kernel_x = divider_remainder;
  assign o_tap = tap_q;
  assign o_channel = channel_q;
  assign o_busy = divider_busy;
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) begin
      tag_valid <= 1'b0; kernel_phase <= 1'b0; key_q <= '0;
      tap_q <= '0; channel_q <= '0;
    end else if (i_clear || !i_candidate_valid) begin
      tag_valid <= 1'b0; kernel_phase <= 1'b0;
    end else if (!same_candidate) begin
      tag_valid <= 1'b1; kernel_phase <= 1'b0; key_q <= i_candidate_key;
    end else if (next_phase) begin
      tap_q <= divider_quotient; channel_q <= divider_remainder; kernel_phase <= 1'b1;
    end
  end
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/geometry/conv_im2col_geometry.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// =============================================================================
// 模块名：conv_im2col_geometry
// 功能描述：
//   检查卷积配置合法性并准备坐标、通道、窗口回收、缓存索引与步长参数；共享
//   乘法结果用于运行地址与预取地址计算，并通过历史位置表加速描述符解码。
// 优化说明：
//   1. 综合模式下跳过未使用的参考边界比较（g_coordinate_bound），直接采用
//      行为级 35 位加法计算候选坐标和；
//   2. 预计算坐标区间（g_range 与 g_window_range）用纯行为级减法及 16+19
//      高段自增/自减进位选择替代 28 组 35 位 parallel_prefix_add；
//   3. 对由 o_row_wrap / o_tap_wrap 互斥选择的区间端点在比较前复用多路器，
//      将 35 位 conv_coordinate_range 实例由 17 组缩减至 12 组；
//   4. 将 g_rank_port、u_history_sum/reduce、g_epoch_candidate 与
//      u_stream_channel 的宽前缀加法器替换为纯行为级定宽加法。
// =============================================================================
module conv_im2col_geometry #(
  parameter int p_size=16,
  parameter int p_slot_w=3,
  parameter int p_lanes=2,
  parameter int p_line_bytes=16,
  parameter bit p_register_cache_request=1'b1,
  parameter bit p_register_descriptor=1'b1,
  parameter int p_cw=$clog2(p_size),
  localparam int p_lane_bytes=p_lanes <= 4 ? 4 : (1 << $clog2(p_lanes)),
  localparam int p_cache_read_bytes=p_lane_bytes < p_line_bytes ? p_lane_bytes : p_line_bytes,
  localparam int p_word_shift=$clog2(p_cache_read_bytes),
  localparam int p_tile_count_w=$clog2(p_size+1),
  localparam int p_chunk_count_w=$clog2(p_lanes+1),
  localparam int p_saved_group_lanes=p_lanes <= 16 ? p_lane_bytes : 4,
  localparam int p_coord_w=35,
  localparam int p_prefetch_count_width=$clog2(p_line_bytes + 2),
  localparam int p_prepared_tile_width=528+3*p_tile_count_w+p_slot_w+p_saved_group_lanes-p_word_shift
)(
  input wire i_clk, // 回绕状态寄存器的工作时钟。
  input wire i_rst_n, // 低有效异步复位。
  input wire i_cfg_valid, // 新卷积配置有效。
  input wire i_cfg_ready, // 新卷积配置可被接收。
  input wire i_error, // 当前任务发生错误，清除组起点坐标。
  input wire i_prepared_position_valid, // 已按完整描述符核对的输出位置有效。
  input wire [31:0] i_prepared_output_y, // 已准备的输出行坐标。
  input wire [15:0] i_prepared_output_x, // 已准备的输出列坐标。
  input wire conv_im2col_pkg::conv_cfg_t i_cfg, // 待接收的卷积配置。
  input wire conv_im2col_frontend_pkg::st_t i_state, // 当前运行状态。
  input wire conv_im2col_pkg::conv_cfg_t i_c, // 已保存的卷积配置。
  input wire [31:0] i_p0, // 分块起始输出位置。
  input wire [31:0] i_q0, // 分块起始归约位置。
  input wire [31:0] i_tap0, // 分块初始卷积核位置。
  input wire [15:0] i_ox_q, // 当前输出列坐标。
  input wire [15:0] i_oy_q, // 当前输出行坐标。
  input wire [15:0] i_ky_q, // 当前卷积核行坐标。
  input wire [15:0] i_kx_q, // 当前卷积核列坐标。
  input wire [15:0] i_ch_q, // 当前通道的十六位索引。
  input wire [15:0] i_kx0_q, // 分块初始卷积核列。
  input wire [15:0] i_ch0_q, // 分块的初始通道索引。
  input wire [31:0] i_ch, // 当前通道的扩展索引。
  input wire signed [p_coord_w-1:0] i_ix, // 当前输入列坐标。
  input wire signed [p_coord_w-1:0] i_iy, // 当前输入行坐标。
  input wire [31:0] i_pixel_index, // 当前输入像素的线性索引。
  input wire [3:0][31:0] i_coordinate_product_q, // 坐标生成阶段保存的四个乘积。
  input wire [1:0][32:0] i_coordinate_sum_q, // 坐标生成阶段保存的列、行加法结果。
  input wire [1:0] i_coordinate_borrow_q, // 坐标减去填充值时的列、行借位。
  input wire [31:0] i_channel_product, // 已保存的像素通道乘积。
  input wire [31:0] i_group_base_addr, // 当前输入像素的通道组起始地址。
  input wire [31:0] i_tap_group_base, // 当前卷积核位置的通道组地址。
  input wire [31:0] i_row_group_base, // 当前输出行起点的通道组地址。
  input wire [31:0] i_addr, // 当前请求的字节地址。
  input wire [31:0] i_saved_word_addr, // 运行寄存器保存的数据字地址
  input wire [p_chunk_count_w-1:0] i_chunk_count, // 当前输出传输包含的列数。
  input wire [p_lanes:0] i_chunk_selected, // 当前传输列数的并行选择位。
  input wire [31:0] i_decode_index, // 通用除法解码的当前计数。
  input wire [31:0] i_decode_outer, // 通用除法解码得到的商。
  input wire [31:0] i_decode_inner, // 通用除法解码得到的余数。
  input wire i_incoming_next_position_fast, // 输入描述符复用下一输出位置。
  input wire [15:0] i_window_next_ch, // 下一窗口位置的初始通道索引。
  input wire [15:0] i_request_y_q, // 已保存请求的输入行坐标。
  input wire [3:0] i_p_cache_valid, // 四个输出位置历史项的有效位。
  input wire i_last_p_valid, // 最近输出位置历史项有效。
  input wire [31:0] i_last_p, // 最近一次解码的输出位置。
  input wire i_last_p_overflow_q, // 最近输出位置的上界计算产生进位。
  input wire [15:0] i_last_y, // 历史输出位置的行坐标。
  input wire [15:0] i_last_x, // 历史输出位置的列坐标。
  input wire [31:0] i_incoming_pixel, // 已准备描述符的像素索引。
  input wire [3:0] i_prefetch_phase, // 预取地址生成的当前阶段。
  input wire [31:0] i_pf_address_term, // 预取地址生成需要累加的地址分量。
  input wire signed [p_coord_w-1:0] i_pfa_y, // 待计算预取位置的输入行坐标。
  input wire [31:0] i_pfa_channel, // 待计算预取位置的通道索引。
  input wire [31:0] i_pf0_x, // 预取第一阶段的输入列坐标。
  input wire [31:0] i_pf0_y, // 预取第一阶段的输入行坐标。
  input wire [31:0] i_pf1_pixel, // 预取第二阶段的线性像素索引。
  input wire [31:0] i_pf1_channel, // 预取第二阶段的通道索引。
  input wire signed [p_coord_w-1:0] i_request_y, // 当前请求的输入行坐标。
  input wire [1:0] i_address_step_phase, // 地址步长准备阶段。
  input wire signed [32:0] i_row_wrap_dx, // 输出位置换行的有符号输入列位移。
  input wire signed [32:0] i_tap_wrap_dx, // 卷积核换行的有符号输入列位移。
  input wire signed [32:0] i_row_wrap_pixels, // 输出位置换行的有符号像素位移。
  input wire signed [32:0] i_tap_wrap_pixels, // 卷积核换行的有符号像素位移。
  input wire [31:0] i_row_step_bytes, // 相邻输出位置沿列推进的字节数。
  input wire [31:0] i_tap_step_bytes, // 相邻卷积核位置沿列推进的字节数。
  input wire [31:0] i_row_wrap_bytes, // 输出位置换行的字节位移。
  input wire [31:0] i_tap_wrap_bytes, // 卷积核换行的字节位移。
  input wire signed [p_coord_w-1:0] i_row_base_ix, // 当前输出行起点的输入列坐标。
  input wire signed [p_coord_w-1:0] i_row_base_iy, // 当前输出行起点的输入行坐标。
  input wire [31:0] i_row_base_pixel, // 当前输出行起点的线性像素索引。
  input wire [31:0] i_row_base_addr, // 当前输出行起点的字节地址。
  input wire i_row_wrap_q, // 已保存的输出位置换行标志。
  input wire i_tap_wrap_q, // 已保存的卷积核换行标志。
  input wire [p_prepared_tile_width-1:0] i_committing_tile_packed, // 待接收分块的完整准备数据。
  input wire i_tile_commit, // 当前周期接收描述符。
  output wire o_cfg_ok, // 配置检查通过。
  output wire o_cfg_basic_valid, // 新配置的基本参数有效。
  output wire [2:0] o_cfg_prepare_phase, // 配置计算和检查阶段。
  output wire [63:0] o_cfg_input_bytes, // 计算得到的输入张量字节数。
  output wire [31:0] o_cfg_red, // 计算得到的归约长度。
  output wire [31:0] o_cfg_positions, // 计算得到的输出位置总数。
  output wire [15:0] o_last_group_channel_q, // 通道组内最后一个有效通道索引。
  output wire o_group_nonzero_q, // 配置中的每组通道数非零。
  output wire [31:0] o_channel_addr, // 当前输入位置的完整通道字节地址。
  output wire [31:0] o_next_row_group_base, // 下一输出行的通道组地址。
  output wire [2:0] o_decode_end_o_equal, // 三种除法解码对应的行末比较结果。
  output wire o_short_pixel_q, // 短像素模式下按窗口粒度缩放像素索引。
  output wire [15:0] o_last_output_row_q, // 最后一个输出行索引。
  output wire [15:0] o_second_last_row_q, // 倒数第二个输出行索引。
  output wire [15:0] o_last_output_col_q, // 最后一个输出列索引。
  output wire [15:0] o_second_last_col_q, // 倒数第二个输出列索引。
  output wire [15:0] o_last_kernel_col_q, // 最后一个卷积核列索引。
  output wire o_kernel_width_valid_q, // 配置中的卷积核宽度非零。
  output wire o_history_limit_carry, // 历史位置上界低位运算产生进位。
  output wire o_p_fast_valid, // 输出位置快速解码结果有效。
  output wire o_p_fast_wrap, // 历史快速解码得到的输出换行标志。
  output wire [31:0] o_p_fast_y, // 历史快速解码得到的输出行坐标。
  output wire [31:0] o_p_fast_x, // 历史快速解码得到的输出列坐标。
  output wire [1:0] o_p_cache_select, // 需要保存的输出位置历史项。
  output wire [31:0] o_request_rank, // 当前请求对应的完整窗口顺序。
  output wire [1:0][31:0] o_rank_result, // 当前请求和预取请求的完整窗口顺序。
  output wire o_window_index_valid_q, // 窗口索引满足缓存配置的使用条件。
  output wire [4:0] o_window_index_shift_q, // 窗口索引的右移位数。
  output wire [31:0] o_pf_step_base, // 预取跨度计算的最小像素步长。
  output wire [4:0] o_current_q_div3, // 当前归约位置除以三的商。
  output wire [15:0] o_current_q_remainder, // 当前归约位置除以三的余数。
  output wire [4:0][31:0] o_epoch_o_sum, // 不同请求来源的通道偏移累加结果。
  output wire [31:0] o_stream_channel_full, // 流式推进后的完整通道索引。
  output wire [p_coord_w-1:0] o_bound_sum [7], // 七种候选坐标的边界计算结果。
  output wire [6:0] o_bound_valid, // 七种候选坐标对应的范围有效位。
  output wire [2:0] o_skip_bound_valid, // 跨分组位置对应的范围有效位。
  output wire [2:0] o_window_padding, // 三个窗口位置对应的填充标志。
  output wire o_next_word_o_equal, // 下一读取位置到达缓存字边界。
  output wire o_next_saved_word_equal, // 下一核位置与原保存字标签相同
  output wire signed [p_coord_w-1:0] o_tap_pair_dx, // 相邻核位置对的有符号输入列位移。
  output wire [31:0] o_tap_pair_pixels, // 相邻核位置对的像素位移。
  output wire [31:0] o_tap_pair_bytes, // 相邻核位置对的字节位移。
  output wire o_row_wrap, // 输出位置沿列推进时换行。
  output wire o_tap_wrap, // 卷积核位置沿列推进时换行。
  output wire o_next_row_padding, // 下一输出行起点使用填充值。
  output wire o_next_tap_padding, // 下一卷积核位置使用填充值。
  output wire o_tap_next_o_equal, // 推进后的卷积核列到达最后一列。
  output wire o_row_next_o_equal, // 推进后的输出列到达最后一列。
  output wire signed [p_coord_w-1:0] o_next_row_ix, // 下一输出行起点的输入列坐标。
  output wire signed [p_coord_w-1:0] o_next_row_iy, // 下一输出行起点的输入行坐标。
  output wire signed [p_coord_w-1:0] o_next_tap_ix, // 下一卷积核位置的输入列坐标。
  output wire signed [p_coord_w-1:0] o_next_tap_iy, // 下一卷积核位置的输入行坐标。
  output wire [31:0] o_next_row_pixel, // 下一输出行起点的线性像素索引。
  output wire [31:0] o_next_tap_pixel, // 下一卷积核位置的线性像素索引。
  output wire [31:0] o_next_row_addr, // 下一输出行起点的字节地址。
  output wire [31:0] o_next_tap_addr, // 下一卷积核位置的输入地址。
  output wire o_cfg_output_last, // 初始输出列位于新配置的最后一列。
  output wire o_cfg_kernel_last, // 初始卷积核列位于新配置的最后一列。
  output wire o_cfg_incoming_kernel_last, // 描述符初始核列位于新配置的最后一列。
  output wire o_group_shape_o_valid, // 每组通道数支持位移解码。
  output wire o_kernel_shape_o_valid, // 卷积核宽度支持位移解码。
  output wire [4:0] o_group_width_shift, // 每组通道数对应的二进制位移量。
  output wire [4:0] o_kernel_width_shift, // 卷积核宽度对应的二进制位移量。
  output wire [5:0] o_k_decode_value, // 三列卷积核的行列解码结果。
  output wire [1:0][32:0] o_coordinate_product_sum, // 坐标乘积相加后的列、行结果。
  output wire [1:0][16:0] o_coordinate_low_difference, // 坐标低位减去填充值的结果和借位。
  output wire signed [p_coord_w-1:0] o_coordinate_padded_x, // 减去左侧填充量后的输入列坐标。
  output wire signed [p_coord_w-1:0] o_coordinate_padded_y, // 减去顶部填充量后的输入行坐标。
  output wire [31:0] o_group_address_sum, // 通道乘积加输入起始地址的结果。
  output wire [31:0] o_prefetch_address_sum, // 预取输入起始地址与通道乘积之和。
  output wire [31:0] o_prefetch_byte_offset, // 预取通道和像素形成的字节偏移。
  output wire [31:0] o_prefetch_pixel_sum, // 预取行乘积与列坐标之和。
  output wire [3:0][31:0] o_shared_coordinate_product, // 共享乘法器返回的四项坐标乘积。
  output wire [1:0][47:0] o_shared_channel_product // 共享乘法器返回的两项通道乘积。
);
  import conv_im2col_pkg::*;
  import conv_im2col_frontend_pkg::*;

  logic o_cfg_basic_valid_int;
  logic [63:0] o_cfg_input_bytes_int;
  logic o_cfg_ok_int;
  logic [31:0] o_cfg_positions_int;
  logic [2:0] o_cfg_prepare_phase_int;
  logic [31:0] o_cfg_red_int;
  logic o_group_nonzero_q_int;
  logic o_group_shape_o_valid_int;
  logic [4:0] o_group_width_shift_int;
  logic o_kernel_shape_o_valid_int;
  logic [4:0] o_kernel_width_shift_int;
  logic o_kernel_width_valid_q_int;
  logic [15:0] o_last_group_channel_q_int;
  logic [15:0] o_last_kernel_col_q_int;
  logic [15:0] o_last_output_col_q_int;
  logic [15:0] o_last_output_row_q_int;
  logic [31:0] o_next_row_addr_int;
  logic [31:0] o_next_row_group_base_int;
  logic signed [p_coord_w-1:0] o_next_row_ix_int;
  logic signed [p_coord_w-1:0] o_next_row_iy_int;
  logic o_next_row_padding_int;
  logic [31:0] o_next_row_pixel_int;
  logic [31:0] o_next_tap_addr_int;
  logic signed [p_coord_w-1:0] o_next_tap_ix_int;
  logic signed [p_coord_w-1:0] o_next_tap_iy_int;
  logic o_next_tap_padding_int;
  logic [31:0] o_next_tap_pixel_int;
  logic o_p_fast_valid_int;
  logic o_p_fast_wrap_int;
  logic [31:0] o_p_fast_x_int;
  logic [31:0] o_p_fast_y_int;
  logic [31:0] o_pf_step_base_int;
  logic [15:0] o_second_last_col_q_int;
  logic [15:0] o_second_last_row_q_int;
  logic o_short_pixel_q_int;
  logic [31:0] o_tap_pair_bytes_int;
  logic signed [p_coord_w-1:0] o_tap_pair_dx_int;
  logic [31:0] o_tap_pair_pixels_int;
  logic [4:0] o_window_index_shift_q_int;
  logic o_window_index_valid_q_int;
  localparam int p_prepared_count_w = p_tile_count_w;
  localparam int p_prepared_slot_w = p_slot_w;
  localparam int p_prepared_coord_w = p_coord_w;
  `include "conv_im2col_prepared_tile.svh"
  logic cfg_basic_saved;
  logic [31:0] cfg_input_hw;
  logic [31:0] cfg_kernel_taps;
  logic [31:0] cfg_position_product;
  logic [48:0] cfg_tensor_product;
  logic [47:0] cfg_reduction_product;
  logic cfg_address_overflow;
  logic [16:0] channel_byte_offset;
  logic [2:0][31:0] decode_end_i_target;
  logic window_rank_enabled_q;
  logic [3:0] window_rank_shift_q;
  logic [63:0] p_cache_data [4];
  logic [63:0] p_cache_write_data;
  logic p_cache_write_enable;
  logic p_cache_hit;
  logic [15:0] p_cache_y;
  logic [15:0] p_cache_x;
  logic [31:0] p_decode;
  logic [15:0] p_delta;
  logic [15:0] p_wrap_target_q;
  logic [32:0] p_history_delta_q;
  logic [32:0] history_delta_full;
  logic history_range_valid;
  typedef struct packed {
    logic wrap, valid, row_advance;
    logic [16:0] column;
  } history_result_t;
  history_result_t history_result, history_result_q, selected_history;
  logic [16:0] history_limit_i_a;
  logic [16:0] history_limit_i_b;
  logic history_limit_o_less;
  logic unused_history_limit_equal;
  logic [15:0] history_carry_i_a, history_carry_i_b;
  logic unused_history_carry_equal;
  logic [16:0] p_sum_reduced;
  logic unused_p_sum_carry;
  logic unused_p_sum_reduced_carry;
  logic [16:0] p_sum;
  logic [15:0] p_sum_wrap_i_a;
  logic [15:0] p_sum_wrap_i_b;
  logic [15:0] p_sum_wrap_i_target;
  logic p_sum_wrap_o_equal;
  logic unused_p_sum_wrap_carry;
  logic [15:0] p_sum_last_i_target;
  logic p_sum_last_o_equal;
  logic [1:0][15:0] rank_input_y;
  logic [31:0] cfg_pixel_bytes;
  logic [31:0] cfg_line_pixels;
  logic [p_prefetch_count_width-1:0] prefetch_line_pixels;
  logic [4:0][31:0] epoch_i_a;
  logic [4:0][31:0] epoch_i_b;
  logic epoch_i_carry;
  logic [4:0] unused_epoch_carry;
  logic [31:0] stream_epoch_xor;
  logic [31:0] stream_epoch_carry;
  logic [31:0] stream_channel_i_a;
  logic [31:0] stream_channel_i_b;
  logic unused_stream_channel_carry;
  logic [p_coord_w-1:0] bound_a [7];
  logic [p_coord_w-1:0] bound_b [7];
  logic [15:0] bound_limit [7];
  logic [6:0] bound_valid_reference;
  logic [31-p_word_shift:0] next_word_i_target;
  logic [2:0][p_coord_w-1:0] tap_pair_i_a;
  logic [2:0][p_coord_w-1:0] tap_pair_i_b;
  logic [15:0] tap_next_i_a;
  logic [15:0] tap_next_i_b;
  logic [15:0] tap_next_i_target;
  logic tap_next_i_carry_in;
  logic [15:0] row_next_i_a;
  logic [15:0] row_next_i_b;
  logic [15:0] row_next_i_target;
  logic row_next_i_carry_in;
  prepared_tile_t committing_tile;
  logic [31:0] channel_address_sum;
  logic [15:0] cfg_last_output_col;
  logic [15:0] cfg_last_kernel_col;
  logic unused_cfg_output_col_carry;
  logic unused_cfg_kernel_col_carry;
  logic [4:0][31:0] movement_i_a;
  logic [4:0][31:0] movement_i_b;
  logic [4:0][31:0] movement_step_delta, movement_wrap_delta;
  logic [4:0] movement_wrap_select;
  logic [4:0][31:0] movement_o_sum;
  logic [15:0] stride_shape_i_value;
  logic stride_shape_o_valid;
  logic [31:0] pixel_shape_i_value;
  logic pixel_shape_o_valid;
  logic [15:0] group_shape_i_value;
  logic group_shape_check_o_valid;
  logic [15:0] kernel_shape_i_value;
  logic kernel_shape_check_o_valid;
  logic [15:0] output_shape_i_value;
  logic output_shape_o_valid;
  logic output_shape_check_o_valid;
  logic [4:0] output_width_shift;
  logic output_width_nonzero;
  logic [16:0] window_rank_bias_q;
  logic [30:0] window_rank_scaled_last;
  logic [16:0] window_rank_compare_delta;
  logic [15:0] window_rank_compare_q;
  logic window_rank_all_bounded_q;
  logic window_rank_no_bound_q;
  logic prefetch_rank_pfa_q;
  logic [17:0] history_reduce_i_a;
  logic [17:0] history_reduce_i_b;
  logic [17:0] history_reduce_o_sum;
  logic [17:0] history_reduce_generate;
  logic [18:0] history_reduce_full_sum;
  logic history_width_reached;
  logic [16:0] history_column_sum, history_column_reduced;
  logic history_column_advance;
  logic unused_history_reduce_high;
  logic unused_history_delta_carry;
  logic [16:0] history_next_y;
  logic unused_history_next_y_carry;
  logic [2:0] fast_position_source;
  logic [1:0][63:0] fast_position_pair, fast_position_pair_value;
  logic [63:0] fast_position_power, fast_position_cache;
  logic [63:0] fast_position_history, fast_position_next_row;
  logic [63:0] fast_position_data;
  logic [3:0] fast_wrap_source, fast_wrap_value;
  logic fast_wrap_selected;
  logic [5:0] q_decode_value;
  logic [3:0] q_decode_o_quotient;
  logic [1:0] q_decode_o_remainder;
  logic [31:0] prefetch_channel_sum;
  logic [3:0][15:0] coordinate_a;
  logic [3:0][15:0] coordinate_b;
  logic [1:0][31:0] channel_a;
  logic [1:0][15:0] channel_b;
  logic [1:0][1:0][31:0] channel_partial;
  logic [1:0][31:0] channel_upper;
  logic cfg_group_within_input;
  logic [2:0] cfg_dimension_valid;
  logic cfg_s8_offset_valid;
  logic [31:0] cfg_base_step;
  assign committing_tile = prepared_tile_t'(i_committing_tile_packed);
  logic decode_position_equal;
  // 解码计数按三位分组比较，完成条件直接参与已有状态保存。
  conv_descriptor_match #(.p_width(32), .p_preserve_groups(1'b1)) u_decode_position_match (
    .i_a(i_decode_index), .i_b(i_p0), .o_equal(decode_position_equal)
  );
  // 通道偏移保持十七位范围，完整字节地址使用一次定宽求和。

  always_ff @(posedge i_clk) begin
    if (i_state[$clog2(ADDRESS_BASE)])
      channel_byte_offset <= i_c.input_s16 ? {i_ch_q, 1'b0} : {1'b0, i_ch_q};
  end
  conv_full_address_add u_channel_address (
    .i_a(i_group_base_addr), .i_b({15'd0, channel_byte_offset}), .o_sum(channel_address_sum)
  );
  assign o_channel_addr = channel_address_sum;

  // 末列判断随坐标寄存，连续输出周期直接使用已保存的比较结果。

  assign {unused_cfg_output_col_carry, cfg_last_output_col} = {1'b0, i_cfg.output_w} - 17'd1;
  assign {unused_cfg_kernel_col_carry, cfg_last_kernel_col} = {1'b0, i_cfg.kernel_w} - 17'd1;
  assign o_cfg_output_last = i_ox_q == cfg_last_output_col;
  assign o_cfg_kernel_last = i_kx_q == cfg_last_kernel_col;
  assign o_cfg_incoming_kernel_last = i_kx0_q == cfg_last_kernel_col;

  // 列号加一后的末列关系直接检查进位一致性，与列号结果并行。
  assign tap_next_i_a = i_kx_q;
  assign tap_next_i_b = 16'd0;
  assign tap_next_i_target = o_last_kernel_col_q_int;
  assign tap_next_i_carry_in = 1'b1;
  assign o_tap_next_o_equal = (tap_next_i_a + tap_next_i_b + {15'd0, tap_next_i_carry_in}) == tap_next_i_target;
  assign row_next_i_a = i_ox_q;
  assign row_next_i_b = 16'd0;
  assign row_next_i_target = o_last_output_col_q_int;
  assign row_next_i_carry_in = 1'b1;
  assign o_row_next_o_equal = (row_next_i_a + row_next_i_b + {15'd0, row_next_i_carry_in}) == row_next_i_target;

  // 高位是否为零直接检查逐位进位，低十六位独立完成图像范围比较。
  assign bound_a[0] = i_row_base_ix;
  assign bound_a[1] = i_row_base_iy;
  assign bound_a[2] = i_ix;
  assign bound_a[3] = i_iy;
  assign bound_b[0] = o_row_wrap ? p_coord_w'(i_row_wrap_dx) : p_coord_w'(i_c.stride_w);
  assign bound_b[1] = o_row_wrap ? p_coord_w'(i_c.stride_h) : '0;
  assign bound_b[2] = o_tap_wrap ? p_coord_w'(i_tap_wrap_dx) : p_coord_w'(i_c.dilation_w);
  assign bound_b[3] = o_tap_wrap ? p_coord_w'(i_c.dilation_h) : '0;
  assign bound_limit[0] = i_c.input_w;
  assign bound_limit[1] = i_c.input_h;
  assign bound_limit[2] = i_c.input_w;
  assign bound_limit[3] = i_c.input_h;
  assign bound_a[4] = i_row_base_ix;
  assign bound_a[5] = i_row_base_ix;
  assign bound_a[6] = i_row_base_iy;
  assign bound_b[4] = p_coord_w'(i_c.dilation_w);
  assign bound_b[5] = p_coord_w'(i_tap_wrap_dx);
  assign bound_b[6] = p_coord_w'(i_c.dilation_h);
  assign bound_limit[4] = i_c.input_w;
  assign bound_limit[5] = i_c.input_w;
  assign bound_limit[6] = i_c.input_h;
  for (genvar axis = 0; axis < 7; axis++) begin : g_coordinate_bound
    if (1) begin : g_evaluate
`ifdef SYNTHESIS
      // 综合模式下有效位直接来自预计算区间 prepared_valid，无需重复例化参考边界检查。
      assign o_bound_sum[axis]           = bound_a[axis] + bound_b[axis];
      assign bound_valid_reference[axis] = 1'b0;
`else
      // 仿真模式下保留完整坐标和值与范围参考计算，用于断言及四态传播核对。
      conv_coordinate_step #(.p_width(p_coord_w), .p_preserve_range(1'b0)) u_step (
        .i_base(bound_a[axis]), .i_delta(bound_b[axis]), .i_limit(bound_limit[axis]),
        .o_sum(o_bound_sum[axis]), .o_valid(bound_valid_reference[axis])
      );
`endif
    end
  end

  // 固定步长对应的坐标区间在配置准备边沿保存，运行时分别比较高位和低十六位。
  if (1) begin : g_prepared_bounds
    logic [p_coord_w-1:0] skip_sum_0, skip_sum_1;
    logic [p_coord_w-1:0] win_sum_0, win_sum_1, win_sum_2;
    logic skip_valid_0, skip_valid_1, row_y_valid;
    logic win_valid_0, win_valid_1, win_valid_2;

    for (genvar axis = 0; axis < 7; axis++) begin : g_direct_bound_check
      assign o_bound_valid[axis] =
        (o_bound_sum[axis][p_coord_w-1:16] == '0) &&
        (o_bound_sum[axis][15:0] < bound_limit[axis]);
    end

    assign skip_sum_0   = i_row_base_ix + o_tap_pair_dx_int;
    assign skip_sum_1   = i_row_base_ix + (p_coord_w'(i_c.dilation_w) << 1);
    assign skip_valid_0 = (skip_sum_0[p_coord_w-1:16] == '0) && (skip_sum_0[15:0] < i_c.input_w);
    assign skip_valid_1 = (skip_sum_1[p_coord_w-1:16] == '0) && (skip_sum_1[15:0] < i_c.input_w);
    assign row_y_valid  = (i_row_base_iy[p_coord_w-1:16] == '0) && (i_row_base_iy[15:0] < i_c.input_h);
    assign o_skip_bound_valid = {row_y_valid, skip_valid_1, skip_valid_0};

    assign win_sum_0   = o_bound_sum[0] + p_coord_w'(i_c.dilation_w);
    assign win_sum_1   = o_bound_sum[0] - p_coord_w'(i_c.dilation_w);
    assign win_sum_2   = o_bound_sum[1] - p_coord_w'(i_c.dilation_h);
    assign win_valid_0 = (win_sum_0[p_coord_w-1:16] == '0) && (win_sum_0[15:0] < i_c.input_w);
    assign win_valid_1 = (win_sum_1[p_coord_w-1:16] == '0) && (win_sum_1[15:0] < i_c.input_w);
    assign win_valid_2 = (win_sum_2[p_coord_w-1:16] == '0) && (win_sum_2[15:0] < i_c.input_h);

    assign o_window_padding[0] = !win_valid_0 || !o_bound_valid[1];
    assign o_window_padding[1] = !win_valid_1 || !o_bound_valid[1];
    assign o_window_padding[2] = !win_valid_0 || !win_valid_2;
  end

  // 直接复用下一卷积核地址的高位标签与运行字/保存字比较，消除四组 30 位 add_equal 冗余逻辑。
  assign next_word_i_target = i_addr[31:p_word_shift];
  assign o_next_saved_word_equal = (o_next_tap_addr_int[31:p_word_shift] == i_saved_word_addr[31:p_word_shift]);
  assign o_next_word_o_equal = (o_next_tap_addr_int[31:p_word_shift] == next_word_i_target);

  // 双核位置步长在配置准备阶段按相位串行保存，共享单路 35 位加法器。
  assign tap_pair_i_a = {p_coord_w'(i_tap_wrap_bytes), p_coord_w'(32'(i_tap_wrap_pixels)), p_coord_w'(i_tap_wrap_dx)};
  assign tap_pair_i_b = {p_coord_w'(i_tap_step_bytes), p_coord_w'(i_c.dilation_w), p_coord_w'(i_c.dilation_w)};
  logic [p_coord_w-1:0] tap_pair_shared_a, tap_pair_shared_b, tap_pair_shared_sum;
  always_comb begin
    case (i_address_step_phase)
      2'd2: begin tap_pair_shared_a = tap_pair_i_a[0]; tap_pair_shared_b = tap_pair_i_b[0]; end
      2'd1: begin tap_pair_shared_a = tap_pair_i_a[1]; tap_pair_shared_b = tap_pair_i_b[1]; end
      default: begin tap_pair_shared_a = tap_pair_i_a[2]; tap_pair_shared_b = tap_pair_i_b[2]; end
    endcase
    tap_pair_shared_sum = tap_pair_shared_a + tap_pair_shared_b;
  end
  always_ff @(posedge i_clk) begin
    if (i_address_step_phase == 2'd2) o_tap_pair_dx_int <= $signed(tap_pair_shared_sum);
    if (i_address_step_phase == 2'd1) o_tap_pair_pixels_int <= tap_pair_shared_sum[31:0];
    if (i_address_step_phase == 2'd0) o_tap_pair_bytes_int <= tap_pair_shared_sum[31:0];
  end

  // 行、核位置和像素地址各自保留完整三十二位模加法结果。
  assign movement_i_a = {i_pixel_index, i_tap_group_base, i_row_base_pixel, i_row_group_base, i_row_base_addr};
  assign movement_i_b[0] = o_row_wrap ? i_row_wrap_bytes : i_row_step_bytes;
  assign movement_i_b[1] = movement_i_b[0];
  assign movement_i_b[2] = o_row_wrap ? 32'(i_row_wrap_pixels) : {16'd0, i_c.stride_w};
  assign movement_i_b[3] = o_tap_wrap ? i_tap_wrap_bytes : i_tap_step_bytes;
  assign movement_i_b[4] = o_tap_wrap ? 32'(i_tap_wrap_pixels) : {16'd0, i_c.dilation_w};
  assign movement_step_delta = {{16'd0, i_c.dilation_w}, i_tap_step_bytes,
      {16'd0, i_c.stride_w}, i_row_step_bytes, i_row_step_bytes};
  assign movement_wrap_delta = {32'(i_tap_wrap_pixels), i_tap_wrap_bytes,
      32'(i_row_wrap_pixels), i_row_wrap_bytes, i_row_wrap_bytes};
  assign movement_wrap_select = {{2{o_tap_wrap}}, {3{o_row_wrap}}};
  for (genvar source = 0; source < 5; source++) begin : g_movement_sum
    logic [31:0] movement_sum;
    // 行末和核末标志已由寄存器保存，每种地址共用一个完整加法器。
    conv_geometry_movement_add u_sum (
      .i_base(movement_i_a[source]), .i_delta(movement_i_b[source]),
      .o_sum(movement_sum)
    );
`ifdef SYNTHESIS
    assign movement_o_sum[source] = movement_sum;
`else
    always_comb begin
      movement_o_sum[source] = movement_sum;
    end
`endif
  end

  // 配置阶段保存乘积，输出传输期间的行边界和核边界只执行加法与范围判断。
  assign o_row_wrap = i_row_wrap_q;
  assign o_tap_wrap = i_tap_wrap_q;
  always_comb begin
    o_next_row_ix_int = $signed(o_bound_sum[0]);
    o_next_row_iy_int = $signed(o_bound_sum[1]);
    o_next_row_pixel_int=movement_o_sum[2];
    o_next_row_addr_int=movement_o_sum[0];
    o_next_row_group_base_int=movement_o_sum[1];
    // 有效图像坐标的高位必须全为零，低十六位再与图像尺寸比较。
    o_next_row_padding_int = !o_bound_valid[0] || !o_bound_valid[1];
    // 配置阶段保存卷积核末列，当前列判断不再经过加一进位。
    o_next_tap_ix_int = $signed(o_bound_sum[2]);
    o_next_tap_iy_int = $signed(o_bound_sum[3]);
    o_next_tap_pixel_int=movement_o_sum[4];
    o_next_tap_addr_int=movement_o_sum[3];
    o_next_tap_padding_int = !o_bound_valid[2] || !o_bound_valid[3];
  end

  // 配置和分块解码共用分组幂次检查，组合结果由原有控制周期接收。

  assign stride_shape_i_value = i_cfg.stride_h;
  assign stride_shape_o_valid = (stride_shape_i_value != 16'd0) && ((stride_shape_i_value & (stride_shape_i_value - 16'd1)) == 16'd0);

  assign pixel_shape_i_value = cfg_pixel_bytes;
  assign pixel_shape_o_valid = (pixel_shape_i_value != 32'd0) && ((pixel_shape_i_value & (pixel_shape_i_value - 32'd1)) == 32'd0);

  assign group_shape_i_value = i_cfg.group_c;
  assign group_shape_check_o_valid = (group_shape_i_value != 16'd0) && ((group_shape_i_value & (group_shape_i_value - 16'd1)) == 16'd0);

  assign kernel_shape_i_value = i_cfg.kernel_w;
  assign kernel_shape_check_o_valid = (kernel_shape_i_value != 16'd0) && ((kernel_shape_i_value & (kernel_shape_i_value - 16'd1)) == 16'd0);

  assign output_shape_i_value = i_cfg.output_w;
  assign output_shape_check_o_valid = (output_shape_i_value != 16'd0) && ((output_shape_i_value & (output_shape_i_value - 16'd1)) == 16'd0);
  // 形状、移位量和连续通道条件随配置保存，运行阶段直接读取寄存结果。
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) begin
      o_group_shape_o_valid_int <= 1'b0;
      o_kernel_shape_o_valid_int <= 1'b0;
      output_shape_o_valid <= 1'b0;
      output_width_shift <= 5'd0;
      o_group_width_shift_int <= 5'd0;
      o_kernel_width_shift_int <= 5'd0;
    end else if (i_cfg_valid && i_cfg_ready) begin
      o_group_shape_o_valid_int <= group_shape_check_o_valid;
      o_kernel_shape_o_valid_int <= kernel_shape_check_o_valid;
      output_shape_o_valid <= output_shape_check_o_valid;
      output_width_shift <= power_shift({16'd0,i_cfg.output_w});
      o_group_width_shift_int <= power_shift({16'd0,i_cfg.group_c});
      o_kernel_width_shift_int <= power_shift({16'd0,i_cfg.kernel_w});
    end
  end
  function automatic logic [4:0] power_shift(input logic [31:0] value);
    logic [4:0] result;
    result=0;
    for (int b=0;b<32;b++) if (value[b]) result=5'(b);
    return result;
  endfunction
  // 配置准备阶段保存行偏移和限幅阈值，运行时的加法与范围判断并行。

  assign window_rank_scaled_last = {15'd0, o_last_output_row_q_int} << window_rank_shift_q;
  assign window_rank_compare_delta = {1'b0, window_rank_compare_q} - {1'b0, i_c.pad_top};
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) begin
      window_rank_bias_q <= 17'd0;
      window_rank_compare_q <= 16'd0;
      window_rank_all_bounded_q <= 1'b0;
      window_rank_no_bound_q <= 1'b0;
    end else begin
      if (o_cfg_prepare_phase_int == 3'd1) begin
        window_rank_bias_q <= {1'b0, i_c.pad_top} +
          (o_short_pixel_q_int ? (17'd1 << window_rank_shift_q) : 17'd0);
        // 准备期间复用最终阈值寄存器，先保存低位及高位范围分类。
        window_rank_compare_q <= window_rank_scaled_last[15:0];
        window_rank_all_bounded_q <= !(|window_rank_scaled_last[30:16]);
        window_rank_no_bound_q <= |window_rank_scaled_last[30:17];
      end
      if (o_cfg_prepare_phase_int == 3'd2) begin
        window_rank_compare_q <= window_rank_compare_delta[15:0];
        window_rank_all_bounded_q <= window_rank_all_bounded_q && window_rank_compare_delta[16];
        window_rank_no_bound_q <= window_rank_no_bound_q ||
          (!window_rank_all_bounded_q && !window_rank_compare_delta[16]);
      end
    end
  end

  // 预取输入选择随原状态转换保存，计算端口直接使用已寄存的一位选择。
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) prefetch_rank_pfa_q <= 1'b0;
    else if (i_cfg_valid && i_cfg_ready) prefetch_rank_pfa_q <= 1'b0;
    else prefetch_rank_pfa_q <= i_prefetch_phase == 4'd3;
  end

  // 请求和预取各共用一个计算端口，全部结果仍在原请求接收周期使用。
  assign rank_input_y[0] = p_register_cache_request ?
      i_request_y_q : i_request_y[15:0];
  assign rank_input_y[1] = prefetch_rank_pfa_q ? i_pfa_y[15:0] : i_pf0_y[15:0];
  for (genvar row_port = 0; row_port < 2; row_port++) begin : g_rank_port
    logic [17:0] biased_row, rank_row;
    logic [3:0] rank_shift;
    logic limit_reached;

    logic unused_row_carry;

    logic [17:0] rank_i_a, rank_i_b;
    logic rank_i_carry;
    assign rank_i_a = {2'b0, rank_input_y[row_port]};
    assign rank_i_b = {1'b0, window_rank_bias_q};
    assign rank_i_carry = 1'b0;
    // 行偏移采用纯行为级 18 位定宽求和，移位使用缓存的接收寄存级。
    assign {unused_row_carry, biased_row} = {1'b0, rank_i_a} + {1'b0, rank_i_b} + {18'd0, rank_i_carry};
    assign limit_reached = window_rank_all_bounded_q ||
      (!window_rank_no_bound_q && rank_input_y[row_port] >= window_rank_compare_q);
    assign rank_row = limit_reached ? {2'b0, o_last_output_row_q_int} : biased_row;
    assign rank_shift = limit_reached ? 4'd0 : window_rank_shift_q;
    // 在缓存请求保存前完成窗口顺序计算，无效窗口使用最大值。
    assign o_rank_result[row_port] = window_rank_enabled_q ?
        ({14'd0, rank_row} >> rank_shift) : 32'hffff_ffff;
  end
  assign o_request_rank = o_rank_result[0];

  // 位置解码使用已接受的描述符，快速请求的资格条件保证输入位置与保存位置相同。
  // 解码行尾在减去输出宽度之前检查模加法等式，与坐标结果并行。
  logic group_position_valid, group_position_pending, previous_reduction_valid;
  logic [31:0] previous_reduction;
  logic [63:0] group_position_data;
  // 通道位置变化时记录该组首个输出位置，供后续组回到相同位置时复用。
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) begin
      group_position_valid <= 1'b0;
      group_position_pending <= 1'b0;
      previous_reduction_valid <= 1'b0;
      previous_reduction <= '0;
      group_position_data <= '0;
    end else if ((i_cfg_valid && i_cfg_ready) || i_error) begin
      group_position_valid <= 1'b0;
      group_position_pending <= 1'b0;
      previous_reduction_valid <= 1'b0;
    end else if (i_tile_commit && !committing_tile.invalid) begin
      group_position_pending <= !previous_reduction_valid ||
          committing_tile.reduction != previous_reduction;
      previous_reduction <= committing_tile.reduction;
      previous_reduction_valid <= 1'b1;
    end else if (p_cache_write_enable && group_position_pending) begin
      group_position_data <= p_cache_write_data;
      group_position_valid <= 1'b1;
      group_position_pending <= 1'b0;
    end
  end
  assign p_decode = i_p0;
  assign o_p_cache_select = 2'(p_decode >> p_cw);
  if (p_register_cache_request) begin : g_saved_position_lookup
    logic [1:0] lookup_index;
    logic [63:0] lookup_data;
    logic lookup_hit, regular_hit, group_hit;
    logic hit_q;
    logic [31:0] coordinates_q;

    // 描述符提交时读取历史项，命中判断和坐标在执行解码前共同保存。
    assign lookup_index = 2'(committing_tile.position >> p_cw);
    assign lookup_data = p_cache_data[lookup_index];
    logic lookup_tag_equal;
    // 历史项标签按三位同时比较，命中只归并保存的组结果。
    conv_descriptor_match #(.p_width(32), .p_preserve_groups(1'b1)) u_history_tag (
      .i_a(lookup_data[63:32]), .i_b(committing_tile.position), .o_equal(lookup_tag_equal)
    );
    assign regular_hit = i_p_cache_valid[lookup_index] && lookup_tag_equal;
    assign group_hit = group_position_valid && group_position_data[63:32] == committing_tile.position;
    assign lookup_hit = regular_hit || group_hit;
    always_ff @(posedge i_clk or negedge i_rst_n) begin
      if (!i_rst_n) hit_q <= 1'b0;
      else if (i_cfg_valid && i_cfg_ready) hit_q <= 1'b0;
      else if (i_tile_commit && !committing_tile.invalid) hit_q <= lookup_hit;
      else if (p_cache_write_enable) hit_q <= 1'b1;
    end
    // 当前坐标写入历史表时，同一项的保存结果同步更新。
    always_ff @(posedge i_clk) begin
      if (i_tile_commit && !committing_tile.invalid)
        coordinates_q <= regular_hit ? lookup_data[31:0] : group_position_data[31:0];
      else if (p_cache_write_enable) coordinates_q <= p_cache_write_data[31:0];
    end
    assign p_cache_hit = hit_q;
    assign {p_cache_y, p_cache_x} = coordinates_q;
`ifdef NPU_SIM_ASSERT
    always @(posedge i_clk) begin
      if (i_rst_n) begin
        assert (!(i_tile_commit && !committing_tile.invalid && p_cache_write_enable));
        if (i_state[$clog2(P_DECODE)]) begin
          assert (hit_q == ((i_p_cache_valid[o_p_cache_select] &&
              p_cache_data[o_p_cache_select][63:32] == i_p0) ||
              (group_position_valid && group_position_data[63:32] == i_p0)));
          if (hit_q) assert (coordinates_q ==
              ((i_p_cache_valid[o_p_cache_select] &&
                p_cache_data[o_p_cache_select][63:32] == i_p0) ?
               p_cache_data[o_p_cache_select][31:0] : group_position_data[31:0]));
        end
      end
    end
`endif
  end else begin : g_current_position_lookup
    logic [31:0] lookup_key;
    logic regular_hit, group_hit;
    assign lookup_key = p_cache_data[o_p_cache_select][63:32];
    assign group_hit = group_position_valid && group_position_data[63:32] == p_decode;
    assign {p_cache_y, p_cache_x} = regular_hit ? p_cache_data[o_p_cache_select][31:0] : group_position_data[31:0];
    logic lookup_tag_equal;
    conv_descriptor_match #(.p_width(32), .p_preserve_groups(1'b1)) u_history_tag (
      .i_a(lookup_key), .i_b(p_decode), .o_equal(lookup_tag_equal)
    );
    assign regular_hit = i_p_cache_valid[o_p_cache_select] && lookup_tag_equal;
    assign p_cache_hit = regular_hit || group_hit;
  end
  assign p_cache_write_enable = i_rst_n &&
      ((i_state[$clog2(P_DECODE)] && o_p_fast_valid_int) ||
       (i_state[$clog2(P_WAIT)] && decode_position_equal));
  assign p_cache_write_data = i_state[$clog2(P_DECODE)] ?
      {i_p0, 16'(o_p_fast_y_int), 16'(o_p_fast_x_int)} : {i_p0, 16'(i_decode_outer), 16'(i_decode_inner)};
  // 只有解码成功才更新有效项，未使用的数据不需要复位写端口。
  always_ff @(posedge i_clk) begin
    if (p_cache_write_enable) p_cache_data[o_p_cache_select] <= p_cache_write_data;
  end

  // 三个解码范围共享同一次 32 位加一结果与高 16 位零检查，降低重复比较器面积。
  assign decode_end_i_target[0] = {16'd0, i_c.output_w};
  assign decode_end_i_target[1] = {16'd0, i_c.group_c};
  assign decode_end_i_target[2] = {16'd0, i_c.kernel_w};
  logic [31:0] decode_inner_plus1;
  logic        decode_inner_high_zero;
  assign decode_inner_plus1 = i_decode_inner + 32'd1;
  assign decode_inner_high_zero = (decode_inner_plus1[31:16] == 16'd0);
  for (genvar decode_dimension = 0; decode_dimension < 3; decode_dimension++) begin : g_decode_end
    assign o_decode_end_o_equal[decode_dimension] =
        decode_inner_high_zero && (decode_inner_plus1[15:0] == decode_end_i_target[decode_dimension][15:0]);
  end
  // 位置差采用纯行为级 33 位减法并在描述符提交时保存；历史位置更新为当前位置时，差值同时归零。
  assign history_delta_full = {1'b0, committing_tile.position} - {1'b0, i_last_p};
  assign unused_history_delta_carry = 1'b0;
  assign history_carry_i_a = ~i_c.output_w;
  assign history_carry_i_b = i_p0[15:0];
  assign o_history_limit_carry = history_carry_i_a < history_carry_i_b;
  assign unused_history_carry_equal = 1'b0;
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) p_history_delta_q <= 33'd0;
    else if (i_tile_commit && !committing_tile.invalid) p_history_delta_q <= history_delta_full;
    else if (p_cache_write_enable) p_history_delta_q <= 33'd0;
  end
  // 完整差值同时覆盖前向范围与借位，行末溢出位保留三十二位位置语义。
  assign history_limit_i_a = {1'b0, i_c.output_w};
  assign history_limit_i_b = p_history_delta_q[16:0];
  assign history_limit_o_less = history_limit_i_a < history_limit_i_b;
  assign unused_history_limit_equal = 1'b0;
  assign history_range_valid = i_last_p_valid && !i_last_p_overflow_q &&
      !(|p_history_delta_q[32:17]) && !history_limit_o_less;
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) p_wrap_target_q <= 16'd0;
    else if (i_cfg_valid && i_cfg_ready) p_wrap_target_q <= {i_cfg.output_w[14:0], 1'b0} - 16'd1;
  end
  // 位置与位置差在同一个提交事件保存，历史位置更新时差值同时归零。
  assign p_delta = p_history_delta_q[15:0];
  assign {unused_p_sum_carry, p_sum} = {2'b0, i_last_x} + {2'b0, p_delta};

  // 历史列、位置增量和输出宽度先经 3:2 压缩，再以纯行为级 18 位加法求值。
  assign history_reduce_i_a = {2'b0, i_last_x} ^ {2'b0, p_delta} ^ ~{2'b0, i_c.output_w};
  assign history_reduce_generate = ({2'b0, i_last_x} & {2'b0, p_delta}) |
    (({2'b0, i_last_x} | {2'b0, p_delta}) & ~{2'b0, i_c.output_w});
  assign {unused_history_reduce_high, history_reduce_i_b} = {history_reduce_generate, 1'b1};
  assign history_reduce_full_sum = {1'b0, history_reduce_i_a} + {1'b0, history_reduce_i_b};
  assign {unused_p_sum_reduced_carry, history_reduce_o_sum} = history_reduce_full_sum;
  assign p_sum_reduced = history_reduce_o_sum[16:0];
  assign history_width_reached = !history_reduce_o_sum[17];

  // 历史起点持续准备，接收位置在原描述符边沿形成列与换行候选。
    assign history_column_sum = p_sum;
    assign history_column_reduced = p_sum_reduced;
    assign history_column_advance = history_width_reached;
  

  // 直接复用 p_sum[15:0] 进行行末与换行目标相等比较，避免重复 16 位 add_equal 与并行比较树。
  assign p_sum_wrap_i_a = i_last_x;
  logic history_last_after, history_wrap_after, history_wrap_selected;
  logic unused_history_last_equal, unused_history_wrap_equal;
  assign p_sum_wrap_i_b = p_history_delta_q[15:0];
  assign unused_p_sum_wrap_carry = 1'b0;
  assign p_sum_wrap_i_target = p_wrap_target_q;
  assign p_sum_wrap_o_equal = (p_sum[15:0] == p_sum_wrap_i_target);
  assign p_sum_last_i_target = o_last_output_col_q_int;
  assign p_sum_last_o_equal = (p_sum[15:0] == p_sum_last_i_target);
  assign history_last_after = (p_sum_last_i_target < i_last_x);
  assign unused_history_last_equal = 1'b0;
  assign history_wrap_after = (p_sum_wrap_i_target < i_last_x);
  assign unused_history_wrap_equal = 1'b0;
  conv_output_width_nonzero u_output_width_nonzero (
    .i_width(i_c.output_w), .o_nonzero(output_width_nonzero)
  );
  conv_history_wrap_select u_history_wrap (
    .i_width_nonzero(output_width_nonzero), .i_sum_last_equal(p_sum_last_o_equal),
    .i_last_after(history_last_after), .i_sum_wrap_equal(p_sum_wrap_o_equal),
    .i_last_col_high(o_last_output_col_q_int[15]), .i_wrap_after(history_wrap_after),
    .o_wrap(history_wrap_selected)
  );
  always_comb begin
    history_result.valid = history_range_valid;
    history_result.row_advance = history_column_advance;
    history_result.column = history_column_advance ? history_column_reduced : history_column_sum;
    history_result.wrap = history_wrap_selected;
  end
    always_ff @(posedge i_clk) begin
      if (i_state[$clog2(P_HISTORY)]) history_result_q <= history_result;
    end
    assign selected_history = history_result_q;
  
  // 相邻行坐标独立求和，行边界结果只控制末端选择。
  conv_history_row_increment u_history_next_y (
    .i_row(i_last_y), .o_row(history_next_y), .o_carry(unused_history_next_y_carry)
  );
  // 各坐标来源独立形成候选，历史行进位只参与末端掩码选择。
  logic [5:0] position_nonzero_group;
  logic position_nonzero;
  // 已保存位置按六位并行检查零值，完整判断只归并六个组结果。
  for (genvar group_index = 0; group_index < 6; group_index++) begin : g_position_nonzero
    localparam int p_first = group_index * 6;
    localparam int p_bits = 32 - p_first < 6 ? 32 - p_first : 6;
    assign position_nonzero_group[group_index] = |p_decode[p_first+:p_bits];
  end
  assign position_nonzero = |position_nonzero_group;
  assign fast_position_source[0] = position_nonzero && output_shape_o_valid;
  assign fast_position_source[1] = position_nonzero && !output_shape_o_valid && p_cache_hit;
  assign fast_position_source[2] = position_nonzero && !output_shape_o_valid &&
    !p_cache_hit && selected_history.valid;
  assign fast_position_power = {p_decode >> output_width_shift, p_decode & {16'd0, o_last_output_col_q_int}};
  assign fast_position_cache = {32'(p_cache_y), 32'(p_cache_x)};
  assign fast_position_history = {32'(i_last_y),
    p_register_descriptor ? 32'(selected_history.column) : 32'(history_column_sum)};
  assign fast_position_next_row = {32'(history_next_y),
    p_register_descriptor ? 32'(selected_history.column) : 32'(history_column_reduced)};
  assign fast_position_pair_value[0] = (fast_position_power & {64{fast_position_source[0]}}) |
    (fast_position_cache & {64{fast_position_source[1]}});
  assign fast_position_pair_value[1] =
    (fast_position_history & {64{fast_position_source[2] && !selected_history.row_advance}}) |
    (fast_position_next_row & {64{fast_position_source[2] && selected_history.row_advance}});
  // 十六位列、行坐标保留末级选择边界，完整高位随使用结果进行综合优化。
  for (genvar pair = 0; pair < 2; pair++) begin : g_position_pair
    for (genvar bit_index = 0; bit_index < 64; bit_index++) begin : g_bit
      logic coordinate_bit;
      assign coordinate_bit = fast_position_pair_value[pair][bit_index];
      assign fast_position_pair[pair][bit_index] = coordinate_bit;
    end
  end
  assign fast_position_data = fast_position_pair[0] | fast_position_pair[1];
  // 四种列末结果先完成各自比较，位置来源只参与末级选择。
  assign fast_wrap_source = {fast_position_source, !(|fast_position_source)};
  assign fast_wrap_value[0] = output_width_nonzero && o_last_output_col_q_int == 16'd0;
  logic [5:0] power_wrap_group;
  logic cached_column_last;
  // 掩码位置的末列比较按三位并行形成关系，组结果只归并一次。
  for (genvar group_index = 0; group_index < 6; group_index++) begin : g_power_wrap
    localparam int p_first = group_index * 3;
    localparam int p_bits = 16 - p_first < 3 ? 16 - p_first : 3;
    assign power_wrap_group[group_index] =
        (p_decode[p_first+:p_bits] & o_last_output_col_q_int[p_first+:p_bits]) ==
        o_last_output_col_q_int[p_first+:p_bits];
  end
  conv_descriptor_match #(.p_width(16), .p_preserve_groups(1'b1)) u_cached_column_last (
    .i_a(p_cache_x), .i_b(o_last_output_col_q_int), .o_equal(cached_column_last)
  );
  assign fast_wrap_value[1] = &power_wrap_group;
  assign fast_wrap_value[2] = output_width_nonzero && cached_column_last;
  assign fast_wrap_value[3] = selected_history.wrap;
  onehot_mux #(.p_choices(4), .p_width(1)) u_fast_wrap (
    .i_select(fast_wrap_source), .i_data(fast_wrap_value), .o_data(fast_wrap_selected)
  );
  always_comb begin
    o_p_fast_valid_int=0;o_p_fast_y_int=0;o_p_fast_x_int=0;
    o_p_fast_wrap_int = output_width_nonzero && o_last_output_col_q_int == 16'd0;
    if (!position_nonzero) o_p_fast_valid_int=1;
    else if (output_shape_o_valid) begin
      // 二次幂输出宽度通过移位和掩码直接得到行列坐标。
      o_p_fast_valid_int=1;o_p_fast_y_int=p_decode>>output_width_shift;
      o_p_fast_x_int=p_decode&{16'd0,o_last_output_col_q_int};
      o_p_fast_wrap_int=o_p_fast_x_int=={16'd0,o_last_output_col_q_int};
    end
    else if (p_cache_hit) begin
      o_p_fast_valid_int=1;o_p_fast_y_int=32'(p_cache_y);o_p_fast_x_int=32'(p_cache_x);
      o_p_fast_wrap_int = output_width_nonzero && p_cache_x == o_last_output_col_q_int;
    end else if (selected_history.valid) begin
      o_p_fast_valid_int = 1'b1;
      o_p_fast_y_int = selected_history.row_advance ? 32'(history_next_y) : 32'(i_last_y);
      o_p_fast_x_int = 32'(selected_history.column);
      o_p_fast_wrap_int = selected_history.wrap;
    end
`ifdef SYNTHESIS
    {o_p_fast_y_int, o_p_fast_x_int} = fast_position_data;
    o_p_fast_wrap_int = fast_wrap_selected;
`endif
    if (i_prepared_position_valid) begin
      o_p_fast_valid_int = 1'b1;
      o_p_fast_y_int = i_prepared_output_y;
      o_p_fast_x_int = 32'(i_prepared_output_x);
      o_p_fast_wrap_int = output_width_nonzero && i_prepared_output_x == o_last_output_col_q_int;
    end
  end

  // 五位三通道解码使用完整的组合选择，同时输出商和余数。
  function automatic logic [5:0] divide_three_5(input logic [4:0] value);
    case (value)
      5'd0: divide_three_5 = {4'd0, 2'd0};
      5'd1: divide_three_5 = {4'd0, 2'd1};
      5'd2: divide_three_5 = {4'd0, 2'd2};
      5'd3: divide_three_5 = {4'd1, 2'd0};
      5'd4: divide_three_5 = {4'd1, 2'd1};
      5'd5: divide_three_5 = {4'd1, 2'd2};
      5'd6: divide_three_5 = {4'd2, 2'd0};
      5'd7: divide_three_5 = {4'd2, 2'd1};
      5'd8: divide_three_5 = {4'd2, 2'd2};
      5'd9: divide_three_5 = {4'd3, 2'd0};
      5'd10: divide_three_5 = {4'd3, 2'd1};
      5'd11: divide_three_5 = {4'd3, 2'd2};
      5'd12: divide_three_5 = {4'd4, 2'd0};
      5'd13: divide_three_5 = {4'd4, 2'd1};
      5'd14: divide_three_5 = {4'd4, 2'd2};
      5'd15: divide_three_5 = {4'd5, 2'd0};
      5'd16: divide_three_5 = {4'd5, 2'd1};
      5'd17: divide_three_5 = {4'd5, 2'd2};
      5'd18: divide_three_5 = {4'd6, 2'd0};
      5'd19: divide_three_5 = {4'd6, 2'd1};
      5'd20: divide_three_5 = {4'd6, 2'd2};
      5'd21: divide_three_5 = {4'd7, 2'd0};
      5'd22: divide_three_5 = {4'd7, 2'd1};
      5'd23: divide_three_5 = {4'd7, 2'd2};
      5'd24: divide_three_5 = {4'd8, 2'd0};
      5'd25: divide_three_5 = {4'd8, 2'd1};
      5'd26: divide_three_5 = {4'd8, 2'd2};
      5'd27: divide_three_5 = {4'd9, 2'd0};
      5'd28: divide_three_5 = {4'd9, 2'd1};
      5'd29: divide_three_5 = {4'd9, 2'd2};
      5'd30: divide_three_5 = {4'd10, 2'd0};
      5'd31: divide_three_5 = {4'd10, 2'd1};
      default: divide_three_5 = 'x;
    endcase
  endfunction

  assign q_decode_value = divide_three_5(i_q0[4:0]);
  assign o_k_decode_value = divide_three_5(i_tap0[4:0]);
  assign q_decode_o_quotient = q_decode_value[5:2];
  assign q_decode_o_remainder = q_decode_value[1:0];
  assign o_current_q_div3 = {1'b0, q_decode_o_quotient};
  assign o_current_q_remainder = {i_q0[15:5], 3'b000, q_decode_o_remainder};

  // 每级只保存当前阶段的算术结果，配置宽度扩展保持原有符号关系。

  // 配置阶段只在前端空闲时运行，四路坐标乘法器随后供运行阶段使用。
  always_comb begin
    coordinate_a[0] = i_ox_q;
    coordinate_b[0] = i_c.stride_w;
    coordinate_a[1] = i_oy_q;
    coordinate_b[1] = i_c.stride_h;
    coordinate_a[2] = i_kx_q;
    coordinate_b[2] = i_c.dilation_w;
    coordinate_a[3] = i_ky_q;
    coordinate_b[3] = i_c.dilation_h;
    if (o_cfg_prepare_phase_int == 3'd1) begin
      coordinate_a[0] = i_c.input_h;
      coordinate_b[0] = i_c.input_w;
      coordinate_a[1] = i_c.kernel_h;
      coordinate_b[1] = i_c.kernel_w;
      coordinate_a[2] = i_c.output_h;
      coordinate_b[2] = i_c.output_w;
      coordinate_a[3] = i_c.stride_h;
      coordinate_b[3] = i_c.input_w;
    end else if (o_cfg_prepare_phase_int == 3'd2) begin
      coordinate_a[0] = i_c.output_w;
      coordinate_b[0] = i_c.stride_w;
      coordinate_a[1] = i_c.kernel_w;
      coordinate_b[1] = i_c.dilation_w;
      coordinate_a[2] = i_c.dilation_h;
      coordinate_b[2] = i_c.input_w;
      coordinate_a[3] = i_c.stride_w;
      coordinate_b[3] = i_c.input_c;
    end else if (o_cfg_prepare_phase_int == 3'd3) begin
      coordinate_a[3] = i_c.dilation_w;
      coordinate_b[3] = i_c.input_c;
    end else if (i_state[$clog2(ADDRESS)]) begin
      coordinate_a[0] = i_iy[15:0];
      coordinate_b[0] = i_c.input_w;
    end
  end
  for (genvar product = 0; product < 4; product++) begin : g_coordinate
    assign o_shared_coordinate_product[product] =
        32'(coordinate_a[product]) * 32'(coordinate_b[product]);
  end

  // 两路完整乘积同时保留配置溢出检查所需的高位和运行地址所需的低位。
  always_comb begin
    channel_a[0] = i_pixel_index;
    channel_b[0] = i_c.input_c;
    channel_a[1] = i_pf1_pixel;
    channel_b[1] = i_c.input_c;
    if (o_cfg_prepare_phase_int == 3'd2) begin
      channel_a[0] = cfg_input_hw;
      channel_a[1] = cfg_kernel_taps;
      channel_b[1] = i_c.group_c;
    end else if (i_address_step_phase == 2'd1) begin
      channel_a[0] = i_row_wrap_pixels[31:0];
      channel_a[1] = i_tap_wrap_pixels[31:0];
    end else if (i_prefetch_phase == 4'd5) begin
      channel_a[1] = i_pf0_y;
      channel_b[1] = i_c.input_w;
    end
  end
  for (genvar product = 0; product < 2; product++) begin : g_channel
    // 两个十六位部分积在同一拍保存，下一阶段合并完整四十八位结果。
    always_ff @(posedge i_clk) begin
      channel_partial[product][0] <= channel_a[product][15:0] * channel_b[product];
      channel_partial[product][1] <= channel_a[product][31:16] * channel_b[product];
    end
    assign channel_upper[product] = channel_partial[product][1] +
        {16'd0, channel_partial[product][0][31:16]};
    assign o_shared_channel_product[product] =
        {channel_upper[product], channel_partial[product][0][15:0]};
  end

  assign o_coordinate_product_sum[0] = {1'b0, i_coordinate_product_q[0]} + {1'b0, i_coordinate_product_q[2]};
  assign o_coordinate_product_sum[1] = {1'b0, i_coordinate_product_q[1]} + {1'b0, i_coordinate_product_q[3]};
  assign o_coordinate_low_difference[0] = {1'b0, i_coordinate_sum_q[0][15:0]} - {1'b0, i_c.pad_left};
  assign o_coordinate_low_difference[1] = {1'b0, i_coordinate_sum_q[1][15:0]} - {1'b0, i_c.pad_top};
  logic [1:0][p_coord_w-17:0] coordinate_high;
  for (genvar axis = 0; axis < 2; axis++) begin : g_coordinate_padding
    // 低半字和借位已经保存，高位保留完整有符号坐标范围。
    assign coordinate_high[axis] = (p_coord_w-16)'(i_coordinate_sum_q[axis][32:16]) -
        (p_coord_w-16)'(i_coordinate_borrow_q[axis]);
  end
  assign o_coordinate_padded_x = $signed({coordinate_high[0], i_coordinate_sum_q[0][15:0]});
  assign o_coordinate_padded_y = $signed({coordinate_high[1], i_coordinate_sum_q[1][15:0]});
  conv_group_base_address u_group_address (
    .i_input_base(i_c.input_base), .i_channel_product(i_channel_product),
    .i_group_offset(i_c.group_offset), .i_input_s16(i_c.input_s16),
    .o_address(o_group_address_sum)
  );
  assign prefetch_channel_sum = i_pf_address_term + i_pf1_channel;
  assign o_prefetch_byte_offset = prefetch_channel_sum << i_c.input_s16;
  assign o_prefetch_address_sum = i_c.input_base + i_pf_address_term;
  assign o_prefetch_pixel_sum = o_shared_channel_product[1][31:0] + i_pf0_x;

  // 行为级 33 位加法检查地址溢出与通道范围。
  logic [32:0] cfg_end_addr;
  assign cfg_end_addr = {1'b0, i_c.input_base} + {1'b0, cfg_tensor_product[31:0]};
  assign cfg_address_overflow = cfg_end_addr[32];
  assign cfg_group_within_input = ({1'b0, i_cfg.group_offset} + {1'b0, i_cfg.group_c}) <= {1'b0, i_cfg.input_c};
  assign cfg_s8_offset_valid = $signed(i_cfg.input_offset) >= -127 && $signed(i_cfg.input_offset) <= 128;

  // 每四个维度独立检查非零值，三个组结果与通道范围并行准备。
  assign cfg_dimension_valid[0] = i_cfg.input_h!=0 && i_cfg.input_w!=0 &&
      i_cfg.input_c!=0 && i_cfg.group_c!=0;
  assign cfg_dimension_valid[1] = i_cfg.kernel_h!=0 && i_cfg.kernel_w!=0 &&
      i_cfg.output_h!=0 && i_cfg.output_w!=0;
  assign cfg_dimension_valid[2] = i_cfg.stride_h!=0 && i_cfg.stride_w!=0 &&
      i_cfg.dilation_h!=0 && i_cfg.dilation_w!=0;
  // 配置乘积经过寄存器后检查溢出。
  always_comb begin
    o_cfg_basic_valid_int=(&cfg_dimension_valid) && cfg_group_within_input;
    if (i_cfg.input_s16) o_cfg_basic_valid_int=o_cfg_basic_valid_int && i_cfg.input_offset==0 && !i_cfg.input_base[0];
    else o_cfg_basic_valid_int=o_cfg_basic_valid_int && cfg_s8_offset_valid;
    o_cfg_input_bytes_int={15'd0,cfg_tensor_product};
    o_cfg_red_int=cfg_reduction_product[31:0];
    o_cfg_positions_int=cfg_position_product;
    o_cfg_ok_int=cfg_basic_saved && cfg_tensor_product[48:32]==0 &&
      cfg_reduction_product[47:32]==0 && !cfg_address_overflow;
  end
  // 配置阶段和有效标志复位，乘积由对应阶段的时钟边沿保存。
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) begin
      o_cfg_prepare_phase_int <= '0;
      cfg_basic_saved <= 1'b0;
    end else if (i_cfg_valid && i_cfg_ready) begin
      o_cfg_prepare_phase_int <= 1;
      cfg_basic_saved <= o_cfg_basic_valid_int;
    end else case (o_cfg_prepare_phase_int)
      1: o_cfg_prepare_phase_int <= 2;
      2: o_cfg_prepare_phase_int <= 3;
      3: o_cfg_prepare_phase_int <= 4;
      4: o_cfg_prepare_phase_int <= 0;
      default: ;
    endcase
  end
  always_ff @(posedge i_clk) begin
    if (!i_rst_n) begin
    end else case (o_cfg_prepare_phase_int)
      1: begin
        cfg_input_hw <= o_shared_coordinate_product[0];
        cfg_kernel_taps <= o_shared_coordinate_product[1];
        cfg_position_product <= o_shared_coordinate_product[2];
      end
      3: begin
        cfg_tensor_product <= {1'b0, o_shared_channel_product[0]} << i_c.input_s16;
        cfg_reduction_product <= o_shared_channel_product[1];
      end
      default: ;
    endcase
  end

  assign cfg_pixel_bytes = 32'(i_cfg.input_c) << i_cfg.input_s16;
  assign cfg_base_step = i_cfg.kernel_w == 16'd1 ? 32'(i_cfg.stride_w) : 32'(i_cfg.dilation_w);
  always_comb begin
    if (cfg_pixel_bytes >= 32'(p_line_bytes)) begin
      cfg_line_pixels = 32'd1;
    end else if (cfg_pixel_bytes == 32'd0) begin
      cfg_line_pixels = 32'(p_line_bytes + 1);
    end else begin
      cfg_line_pixels = 32'd1;
      for (int pb = 1; pb < p_line_bytes; pb++) begin
        if (cfg_pixel_bytes[$clog2(p_line_bytes)-1:0] == ($clog2(p_line_bytes))'(pb))
          cfg_line_pixels = 32'(((p_line_bytes - 1) / pb) + 1);
      end
    end
  end
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) begin
      o_pf_step_base_int <= 32'd1;
      prefetch_line_pixels <= '0;
    end else if (i_cfg_valid && i_cfg_ready) begin
      o_pf_step_base_int <= cfg_base_step;
      prefetch_line_pixels <= p_prefetch_count_width'(cfg_line_pixels);
    end else if (o_cfg_prepare_phase_int == 3'd1) begin
      o_pf_step_base_int <= o_pf_step_base_int < 32'(prefetch_line_pixels) ?
        32'(prefetch_line_pixels) : o_pf_step_base_int;
    end
  end
  always_ff @(posedge i_clk or negedge i_rst_n) begin
    if (!i_rst_n) begin

      window_rank_enabled_q<=0;o_short_pixel_q_int<=0;window_rank_shift_q<=0;o_last_output_row_q_int<=0;
      o_window_index_valid_q_int<=0;o_window_index_shift_q_int<=0;
      o_second_last_row_q_int<=0;o_last_output_col_q_int<=0;o_second_last_col_q_int<=0;
      o_last_kernel_col_q_int <= 16'd0;

      o_last_group_channel_q_int <= 16'hffff;
      o_group_nonzero_q_int <= 1'b0;

      o_kernel_width_valid_q_int <= 1'b0;
    end else if (i_cfg_valid && i_cfg_ready) begin

      window_rank_enabled_q<=stride_shape_o_valid;
      o_short_pixel_q_int<=cfg_pixel_bytes<p_line_bytes;
      o_window_index_valid_q_int<=i_cfg.windowed && i_cfg.input_base[$clog2(p_line_bytes)-1:0]==0 &&
        ((cfg_pixel_bytes>=p_line_bytes && (cfg_pixel_bytes&(p_line_bytes-1))==0) ||
         (pixel_shape_o_valid && cfg_pixel_bytes<p_line_bytes));
      // 短像素只检查缓存行范围内的位，最高有效位直接选择移位数。
      if (p_line_bytes > 0 && (p_line_bytes & (p_line_bytes - 1)) == 0) begin
        o_window_index_shift_q_int <= 5'd0;
        if (cfg_pixel_bytes < p_line_bytes) begin
          o_window_index_shift_q_int <= 5'($clog2(p_line_bytes));
          for (int bit_index = 1; bit_index < $clog2(p_line_bytes); bit_index++) begin
            if (cfg_pixel_bytes[bit_index])
              o_window_index_shift_q_int <= 5'($clog2(p_line_bytes) - bit_index);
          end
        end
      end else begin
        o_window_index_shift_q_int <= cfg_pixel_bytes < p_line_bytes ?
          power_shift(32'(p_line_bytes)) - power_shift(cfg_pixel_bytes) : 5'd0;
      end
      window_rank_shift_q<=4'(power_shift(32'(i_cfg.stride_h)));
      o_last_output_row_q_int<=i_cfg.output_h-16'd1;
      o_second_last_row_q_int<=i_cfg.output_h-16'd2;
      o_last_output_col_q_int<=i_cfg.output_w-16'd1;o_second_last_col_q_int<=i_cfg.output_w-16'd2;
      o_last_kernel_col_q_int <= i_cfg.kernel_w - 16'd1;

      o_last_group_channel_q_int <= i_cfg.group_c - 16'd1;
      o_group_nonzero_q_int <= |i_cfg.group_c;

      o_kernel_width_valid_q_int <= i_cfg.kernel_w != 16'd0;
    end
  end

  assign epoch_i_a[0] = {16'd0, i_window_next_ch};
  assign epoch_i_a[1] = {16'd0, i_ch0_q};
  assign epoch_i_a[2] = i_ch;
  assign stream_epoch_xor = {16'd0, i_c.group_offset} ^ i_ch ^ 32'(i_chunk_count);
  assign stream_epoch_carry = (({16'd0, i_c.group_offset} & i_ch) |
    ({16'd0, i_c.group_offset} & 32'(i_chunk_count)) | (i_ch & 32'(i_chunk_count))) << 1;
  assign epoch_i_a[3] = stream_epoch_xor;
  assign epoch_i_a[4] = i_pfa_channel;
  assign epoch_i_b[0] = {16'd0, i_c.group_offset};
  assign epoch_i_b[1] = {16'd0, i_c.group_offset};
  assign epoch_i_b[2] = {16'd0, i_c.group_offset};
  assign epoch_i_b[3] = stream_epoch_carry;
  assign epoch_i_b[4] = {16'd0, i_c.group_offset};
  assign epoch_i_carry = 1'b0;
  for (genvar candidate = 0; candidate < 5; candidate++) begin : g_epoch_candidate
    if (candidate == 3 && p_lanes <= 16) begin : g_stream_shared
      logic [17:0] stream_channel_sum;
      // 高段和值由所有短步长共用，低段及其进位区间先行计算。
      conv_stream_epoch_sum #(.p_lanes(p_lanes), .p_preserve_low_output(1'b0)) u_stream_epoch (
        .i_offset(i_c.group_offset), .i_channel(i_ch[17:0]),
        .i_selected(i_chunk_selected), .o_sum(stream_channel_sum)
      );
      assign o_epoch_o_sum[candidate] = {14'd0, stream_channel_sum};
      assign unused_epoch_carry[candidate] = 1'b0;
    end else if (candidate == 0 || candidate == 1) begin : g_narrow16
      // 候选 0/1 均为 16 位无符号通道加 16 位组偏移，仅需 17 位行为级加法并零扩展。
      logic [16:0] narrow_sum;
      assign narrow_sum               = {1'b0, epoch_i_a[candidate][15:0]} + {1'b0, epoch_i_b[candidate][15:0]};
      assign o_epoch_o_sum[candidate] = {15'd0, narrow_sum};
      assign unused_epoch_carry[candidate] = 1'b0;
    end else begin : g_general
      assign {unused_epoch_carry[candidate], o_epoch_o_sum[candidate]} =
        {1'b0, epoch_i_a[candidate]} + {1'b0, epoch_i_b[candidate]} + {32'd0, epoch_i_carry};
    end
  end
  assign stream_channel_i_a = i_ch;
  assign stream_channel_i_b = 32'(i_chunk_count);
  assign {unused_stream_channel_carry, o_stream_channel_full} =
    {1'b0, stream_channel_i_a} + {1'b0, stream_channel_i_b} + {32'd0, epoch_i_carry};



  assign o_cfg_basic_valid = o_cfg_basic_valid_int;
  assign o_cfg_input_bytes = o_cfg_input_bytes_int;
  assign o_cfg_ok = o_cfg_ok_int;
  assign o_cfg_positions = o_cfg_positions_int;
  assign o_cfg_prepare_phase = o_cfg_prepare_phase_int;
  assign o_cfg_red = o_cfg_red_int;
  assign o_group_nonzero_q = o_group_nonzero_q_int;
  assign o_group_shape_o_valid = o_group_shape_o_valid_int;
  assign o_group_width_shift = o_group_width_shift_int;
  assign o_kernel_shape_o_valid = o_kernel_shape_o_valid_int;
  assign o_kernel_width_shift = o_kernel_width_shift_int;
  assign o_kernel_width_valid_q = o_kernel_width_valid_q_int;
  assign o_last_group_channel_q = o_last_group_channel_q_int;
  assign o_last_kernel_col_q = o_last_kernel_col_q_int;
  assign o_last_output_col_q = o_last_output_col_q_int;
  assign o_last_output_row_q = o_last_output_row_q_int;
  assign o_next_row_addr = o_next_row_addr_int;
  assign o_next_row_group_base = o_next_row_group_base_int;
  assign o_next_row_ix = o_next_row_ix_int;
  assign o_next_row_iy = o_next_row_iy_int;
  assign o_next_row_padding = o_next_row_padding_int;
  assign o_next_row_pixel = o_next_row_pixel_int;
  assign o_next_tap_addr = o_next_tap_addr_int;
  assign o_next_tap_ix = o_next_tap_ix_int;
  assign o_next_tap_iy = o_next_tap_iy_int;
  assign o_next_tap_padding = o_next_tap_padding_int;
  assign o_next_tap_pixel = o_next_tap_pixel_int;
  assign o_p_fast_valid = o_p_fast_valid_int;
  assign o_p_fast_wrap = o_p_fast_wrap_int;
  assign o_p_fast_x = o_p_fast_x_int;
  assign o_p_fast_y = o_p_fast_y_int;
  assign o_pf_step_base = o_pf_step_base_int;
  assign o_second_last_col_q = o_second_last_col_q_int;
  assign o_second_last_row_q = o_second_last_row_q_int;
  assign o_short_pixel_q = o_short_pixel_q_int;
  assign o_tap_pair_bytes = o_tap_pair_bytes_int;
  assign o_tap_pair_dx = o_tap_pair_dx_int;
  assign o_tap_pair_pixels = o_tap_pair_pixels_int;
  assign o_window_index_shift_q = o_window_index_shift_q_int;
  assign o_window_index_valid_q = o_window_index_valid_q_int;
endmodule

`default_nettype wire
