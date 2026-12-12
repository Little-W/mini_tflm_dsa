`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/control/conv_im2col_control_helpers.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// Consolidated single-caller domain helper modules (3 modules).

// --- conv_runtime_coordinate_select.sv ---
// 选择输出与卷积核坐标的写入字段和值，配置、描述符、错误和运行接收保持既定优先级。
// 状态与运行候选提前准备，描述符提交只参与最后一级选择，所有字段仍在原有边沿保存。
module conv_runtime_coordinate_select #(
  parameter int unsigned p_fields = 6,
  parameter int unsigned p_width = 16
) (
  input wire i_cfg_write, // 当前周期接收配置并保持全部坐标。
  input wire i_tile_commit, // 当前周期选择描述符坐标候选。
  input wire i_stream_error, // 缓存响应错误使运行与状态坐标保持。
  input wire i_stream_accept, // 当前周期选择运行推进坐标候选。
  input wire [p_fields-1:0] i_descriptor_write, // 描述符候选的逐字段写入资格。
  input wire [p_fields-1:0][p_width-1:0] i_descriptor_data, // 描述符准备完成的完整坐标。
  input wire [p_fields-1:0] i_stream_write, // 运行推进候选的逐字段写入资格。
  input wire [p_fields-1:0][p_width-1:0] i_stream_data, // 输出行或卷积核推进后的完整坐标。
  input wire [p_fields-1:0] i_state_write, // 状态解码候选的逐字段写入资格。
  input wire [p_fields-1:0][p_width-1:0] i_state_data, // 状态解码得到的完整坐标。
  output wire [p_fields-1:0] o_write, // 当前边沿需要保存的坐标字段。
  output wire [p_fields-1:0][p_width-1:0] o_data // 与各字段写入资格对应的坐标值。
);

  logic [p_fields-1:0][p_width-1:0] o_data_int;
  logic [p_fields-1:0] o_write_int;
  logic [p_fields-1:0] runtime_write;

  // 错误优先于运行推进，逐字段资格在描述符选择前完成。
  always_comb begin
    runtime_write = i_state_write;
    if (i_stream_error) runtime_write = '0;
    else if (i_stream_accept) runtime_write = i_stream_write;

    o_write_int = runtime_write;
    if (i_cfg_write) o_write_int = '0;
    else if (i_tile_commit) o_write_int = i_descriptor_write;

    // 顺序 if 保留未知控制跳过分支及被选数据中的 X、Z。
    o_data_int = i_state_data;
    if (i_tile_commit) o_data_int = i_descriptor_data;
    else if (i_stream_accept) o_data_int = i_stream_data;
  end

  assign o_data = o_data_int;
  assign o_write = o_write_int;
endmodule

// --- conv_runtime_wrap_difference.sv ---
// 计算十六位步长减去三十三位空间跨度，用于配置阶段保存行和卷积核的回绕位移。
// 低段借位与高段两种结果并行形成，保持完整三十三位模减法及未知输入传播。
module conv_runtime_wrap_difference (
  input wire [15:0] i_step, // 沿列推进的无符号步长。
  input wire [32:0] i_span, // 已保存的完整空间跨度。
  output wire [32:0] o_difference // 步长减去跨度的三十三位回绕结果。
);

  logic [32:0] o_difference_int;
  logic [16:0] low_difference;
  logic [16:0] high_without_borrow;
  logic [16:0] high_with_borrow;
  logic [32:0] complete_difference;

  assign low_difference = {1'b0, i_step} - {1'b0, i_span[15:0]};
  assign high_without_borrow = 17'd0 - i_span[32:16];
  assign high_with_borrow = ~i_span[32:16];
  assign complete_difference = {
    low_difference[16] ? high_with_borrow : high_without_borrow,
    low_difference[15:0]
  };

  // 定宽减法遇到任意未知操作数时，完整结果均为未知值。
  always_comb begin
    o_difference_int = complete_difference;
  end

  assign o_difference = o_difference_int;
endmodule

// --- conv_im2col_error_select.sv ---
// 配置、描述符和运行分支只在末级选择完整的错误标志。
module conv_im2col_error_select (
  input wire i_configuration, // 当前周期接收新配置。
  input wire i_commit, // 当前周期接收描述符。
  input wire [1:0] i_configuration_value, // 配置分支的分块错误和累计错误。
  input wire [1:0] i_commit_value, // 描述符分支的分块错误和累计错误。
  input wire [1:0] i_operation_value, // 运行分支的分块错误和累计错误。
  output wire [1:0] o_value // 按接收优先级选择的完整错误标志。
);
  assign o_value = i_configuration ? i_configuration_value :
      (i_commit ? i_commit_value : i_operation_value);
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/control/conv_im2col_error_update.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 汇总配置、描述符和输出传输状态，生成下一周期需要保存的错误标志。
module conv_im2col_error_update (
  input wire [26:0] i_state, // 当前运行状态。
  input wire i_error, // 已保存的累计错误标志。
  input wire i_configuration_complete, // 配置检查结果已经可用。
  input wire i_configuration_ok, // 配置检查通过。
  input wire i_cfg_fire, // 当前周期接收新配置。
  input wire i_basic_valid, // 新配置的基本参数有效。
  input wire i_tile_commit, // 当前周期接收描述符。
  input wire i_tile_invalid, // 待接收描述符参数无效。
  input wire i_stream_error, // 运行请求返回错误。
  input wire i_stream_accept, // 当前运行输出被接收。
  output wire o_error, // 下一周期的累计错误标志。
  output wire o_tile_error // 下一周期的分块错误脉冲。
);
  import conv_im2col_frontend_pkg::*;

  logic o_error_int;
  logic o_tile_error_int;
  logic saved_error, operation_failure, invalid_operation;
  logic [1:0] parallel_value;
  assign saved_error = i_configuration_complete ? !i_configuration_ok : i_error;
  assign operation_failure = !i_state[$clog2(DESCRIPTOR_CHECK)] && i_stream_error;
  assign invalid_operation = !(|i_state);
  // 运行错误先完成输出接收选择，配置和描述符提交只参与最终结果选择。
  conv_im2col_error_select u_final (
    .i_configuration(i_cfg_fire), .i_commit(i_tile_commit),
    .i_configuration_value({1'b0, !i_basic_valid}),
    .i_commit_value({i_tile_invalid, saved_error || i_tile_invalid}),
    .i_operation_value({operation_failure,
        saved_error || operation_failure || (invalid_operation && !i_stream_accept)}),
    .o_value(parallel_value)
  );
  always_comb begin
    o_error_int = i_error;
    o_tile_error_int = 1'b0;
    {o_tile_error_int, o_error_int} = parallel_value;
  end

  assign o_error = o_error_int;
  assign o_tile_error = o_tile_error_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/control/conv_im2col_state_control.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 并行选择描述符、输出推进和地址计算的下一状态，并确定状态保存条件。
module conv_im2col_state_control #(
  parameter int p_count_width = 5
) (
  input wire conv_im2col_frontend_pkg::st_t i_state, // 当前运行状态。
  input wire conv_im2col_frontend_pkg::st_t i_descriptor_state, // 描述符字段决定的下一状态。
  input wire conv_im2col_frontend_pkg::st_t i_stream_state, // 输出推进后应进入的状态。
  input wire i_descriptor_context, // 当前周期使用描述符状态。
  input wire i_descriptor_eligible, // 描述符已经满足接收资格。
  input wire i_tile_commit, // 当前周期接收描述符。
  input wire i_descriptor_padding, // 已保存描述符需要输出填充值。
  input wire i_saved_word_hit, // 描述符命中已保存的数据字。
  input wire i_live_word_hit, // 描述符命中当前返回的数据字。
  input wire i_fast_position_valid, // 输出位置快速解码结果有效。
  input wire i_prepared_reduction_valid, // 已完成的通道和卷积核坐标准备有效。
  input wire i_group_shape_valid, // 每组通道数支持位移解码。
  input wire i_kernel_shape_valid, // 卷积核宽度支持位移解码。
  input wire [15:0] i_group_channels, // 每个通道组包含的通道数。
  input wire [15:0] i_kernel_width, // 卷积核列数。
  input wire [31:0] i_position, // 分块起始输出位置。
  input wire [31:0] i_reduction, // 分块起始归约位置。
  input wire [31:0] i_tap, // 分块初始卷积核位置。
  input wire [31:0] i_decode_index, // 通用除法解码的当前计数。
  input wire i_position_valid, // 当前输入坐标和归约位置有效。
  input wire i_geometry_tile, // 当前分块使用几何预测。
  input wire [p_count_width-1:0] i_column, // 当前输出列索引。
  input wire i_predictor_busy, // 后续使用预测器正在工作。
  input wire i_hint_pending, // 缓存仍在等待预测提示。
  input wire i_word_hit, // 当前请求命中已保存缓存字。
  input wire i_request_ready, // 当前请求可以被接收。
  input wire i_response_failure, // 缓存返回失败响应。
  input wire i_stream_error, // 运行请求发生错误。
  input wire i_output_accept, // 当前输出传输被接收。
  input wire i_cfg_valid, // 新卷积配置有效。
  input wire i_cfg_ready, // 新卷积配置可被接收。
  output wire conv_im2col_frontend_pkg::st_t o_selected_state, // 本周期需要保存的下一运行状态。
  output wire o_state_update // 本周期允许运行状态寄存器更新。
);
  import conv_im2col_frontend_pkg::*;

  conv_im2col_frontend_pkg::st_t o_selected_state_int;
  logic o_state_update_int;
  st_t operation_state;

  logic [2:0] decode_equal;
  logic [2:0][31:0] decode_target;
  assign decode_target = {i_tap, i_reduction, i_position};
  // 三种解码目标分别保留分组结果，公共计数无需经过串行全宽归并。
  for (genvar target_index = 0; target_index < 3; target_index++) begin : g_decode_match
    conv_descriptor_match #(.p_width(32), .p_preserve_groups(1'b1)) u_match (
      .i_a(i_decode_index), .i_b(decode_target[target_index]), .o_equal(decode_equal[target_index])
    );
  end
  // 流式输出在末级选择运行状态，其余状态并行准备各自的后继值。
  function automatic st_t operation_for(input st_t stream_value);
    st_t operation_value;
    operation_value = i_state;
    unique case (1'b1)
      i_state[$clog2(DESCRIPTOR_CHECK)]: begin
        if (i_descriptor_padding) operation_value = ZERO_STREAM;
        else if (i_saved_word_hit || i_live_word_hit) operation_value = STREAM;
        else operation_value = FETCH;
      end
      (i_state[$clog2(WAIT_WORD)] || i_state[$clog2(STREAM)] || i_state[$clog2(ZERO_STREAM)]):
        operation_value = stream_value;
      i_state[$clog2(P_HISTORY)]: operation_value = P_DECODE;
      i_state[$clog2(P_DECODE)]: begin
        if (i_fast_position_valid) operation_value = Q_DECODE;
        else operation_value = P_START;
      end
      i_state[$clog2(P_START)]: operation_value = P_WAIT;
      i_state[$clog2(P_WAIT)]: operation_value = Q_DECODE;
      i_state[$clog2(Q_DECODE)]: begin
        if (i_prepared_reduction_valid || i_reduction==0 || i_group_shape_valid || (i_group_channels==3 && i_reduction<27)) operation_value = K_DECODE;
        else operation_value = Q_START;
      end
      i_state[$clog2(Q_START)]: operation_value = Q_WAIT;
      i_state[$clog2(Q_WAIT)]: operation_value = K_DECODE;
      i_state[$clog2(K_DECODE)]: begin
        if (i_prepared_reduction_valid || i_kernel_shape_valid || (i_kernel_width==3 && i_tap<9)) operation_value = COORD;
        else operation_value = K_START;
      end
      i_state[$clog2(K_START)]: operation_value = K_WAIT;
      i_state[$clog2(K_WAIT)]: operation_value = COORD;
      i_state[$clog2(COORD)]: operation_value = COORD_SUM;
      i_state[$clog2(COORD_SUM)]: operation_value = COORD_BORROW;
      i_state[$clog2(COORD_BORROW)]: operation_value = COORD_PAD;
      i_state[$clog2(COORD_PAD)]: operation_value = ADDRESS;
      i_state[$clog2(ADDRESS)]: begin
        if (!i_position_valid) operation_value = ZERO_STREAM;
        else operation_value = ADDRESS_PIXEL;
      end
      i_state[$clog2(ADDRESS_PIXEL)]: operation_value = ADDRESS_PRODUCT;
      i_state[$clog2(ADDRESS_PRODUCT)]: operation_value = ADDRESS_MERGE;
      i_state[$clog2(ADDRESS_MERGE)]: operation_value = ADDRESS_BASE;
      i_state[$clog2(ADDRESS_BASE)]: operation_value = ADDRESS_CHANNEL;
      i_state[$clog2(ADDRESS_CHANNEL)]: operation_value = ADDRESS_MATCH;
      i_state[$clog2(ADDRESS_MATCH)]: begin
        if (!i_position_valid) operation_value = ZERO_STREAM;
        else operation_value = FETCH;
      end
      i_state[$clog2(FETCH)]: begin
        if (i_word_hit) operation_value = STREAM;
        else operation_value = WAIT_WORD;
      end
      i_state[$clog2(IDLE)]: ;
      default: operation_value = IDLE;
    endcase
    return operation_value;
  endfunction
  always_comb operation_state = operation_for(IDLE);

  logic stream_context, response_failed;
  logic [3:0] state_source_select;
  logic [3:0][26:0] state_candidate;
  // 打包联合体为同一组状态位提供位向量和枚举表示，保留每一位的四态值。
  union packed {
    st_t state;
    logic [26:0] bits;
  } selected_value;
  st_t selected_state;
  logic [26:0] selected_bits;
  assign selected_value.bits = selected_bits;
  assign selected_state = selected_value.state;
  // 描述符检查在状态顺序中先于流式输出，保留任意状态位组合的选择次序。
  assign stream_context = !i_state[$clog2(DESCRIPTOR_CHECK)] &&
      (i_state[$clog2(WAIT_WORD)] || i_state[$clog2(STREAM)] || i_state[$clog2(ZERO_STREAM)]);
  assign response_failed = i_state[$clog2(WAIT_WORD)] && i_response_failure;
  assign state_source_select[0] = !response_failed && !i_descriptor_context && !stream_context;
  assign state_source_select[1] = !response_failed && !i_descriptor_context && stream_context;
  assign state_source_select[2] = !response_failed && i_descriptor_context;
  assign state_source_select[3] = response_failed;
  assign state_candidate = {IDLE, i_descriptor_state, i_stream_state, operation_state};
  onehot_mux #(.p_choices(4), .p_width(27)) u_state_choice (
      .i_select(state_source_select), .i_data(state_candidate), .o_data(selected_bits)
  );

  // 已知选择条件只经过最终独热选择，未知条件仍按逐项顺序形成相同结果。
  always_comb begin
    o_selected_state_int = operation_for(i_stream_state);
    if (i_descriptor_context) o_selected_state_int = i_descriptor_state;
    if (i_state[$clog2(WAIT_WORD)] && i_response_failure) o_selected_state_int = IDLE;
    o_selected_state_int = selected_state;
  end
  always_comb begin
    o_state_update_int = 1'b1;
    unique case (1'b1)
      (i_state[$clog2(WAIT_WORD)] || i_state[$clog2(STREAM)] || i_state[$clog2(ZERO_STREAM)]): begin
        o_state_update_int = 1'b0;
        if (i_stream_error) o_state_update_int = 1'b1;
        else if (i_output_accept) o_state_update_int = 1'b1;
      end
      i_state[$clog2(P_WAIT)]: o_state_update_int = decode_equal[0];
      i_state[$clog2(Q_WAIT)]: o_state_update_int = decode_equal[1];
      i_state[$clog2(K_WAIT)]: o_state_update_int = decode_equal[2];
      i_state[$clog2(ADDRESS)]: begin
        o_state_update_int = 1'b0;
        if (!i_position_valid) o_state_update_int = 1'b1;
        else if (!i_geometry_tile || i_column!=0 || (!i_predictor_busy && !i_hint_pending)) o_state_update_int = 1'b1;
      end
      i_state[$clog2(FETCH)]: o_state_update_int = i_word_hit || i_request_ready;
      i_state[$clog2(IDLE)]: o_state_update_int = i_descriptor_eligible;
      default: ;
    endcase
    case (i_tile_commit)
      1'b0, 1'b1: ;
      default: o_state_update_int = 1'b1;
    endcase
    if (i_cfg_valid && i_cfg_ready) o_state_update_int = 1'b0;
  end


  assign o_selected_state = o_selected_state_int;
  assign o_state_update = o_state_update_int;
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/im2col/control/conv_im2col_runtime_registers.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// =============================================================================
// 模块名：conv_im2col_runtime_registers
// 功能描述：
//   保存卷积配置、分块位置、输入坐标、通道组基址、数据字缓存和地址生成阶段状态；
//   描述符接收与输出传输保持各字段的既定写入优先级，停顿期间保留运行数据。
// 优化说明：
//   o_tile_done 已在非复位分支首行统一由 i_finishing_tile（stream_output_accept
//   && o_row_last && i_chunk_reaches_end）驱动；移除 case(1'b1) 中
//   i_stream_operation_accept 分支内冗余的 o_tile_done <= 1 赋值，彻底切断
//   i_tile_commit / u_descriptor_admission 到 o_tile_done_reg/D 的 5 级伪优先级链。
// =============================================================================
module conv_im2col_runtime_registers #(
  parameter int p_size = 16,
  parameter int p_slot_width = 3,
  parameter int p_count_width = $clog2(p_size+1),
  parameter int p_chunk_width = 2,
  parameter int p_coord_width = 35,
  parameter int p_read_width = 32,
  parameter int p_word_shift = 2,
  parameter int p_row_high_width = 27,
  parameter int p_cache_sets = 128,
  parameter int p_cache_ways = 2,
  parameter int p_saved_group_lanes = 4,
  parameter bit p_register_descriptor = 1'b0,
  parameter int p_prepared_tile_width = 458+2*p_coord_width+3*p_count_width+p_slot_width+p_saved_group_lanes-p_word_shift
) (
  input wire clk, // 寄存器更新时钟。
  input wire rst_n, // 低有效异步复位。
  input wire conv_im2col_frontend_pkg::st_t i_state, // 当前前端运行状态。
  input wire i_descriptor_check, // 当前周期保存已提交描述符的首字和填充结果。
  input wire [1:0][32:0] i_initial_group, // 配置准备阶段计算的连续分组和跨组位置。
  input wire [3:0] i_stream_update, // 行与卷积核推进时的坐标和地址写入资格。
  input wire [1:0][31:0] i_group_payload, // 当前卷积核位置和输出行需要保存的通道组地址。
  input wire [1:0][p_coord_width-1:0] i_next_row_coordinate, // 下一输出行起点的输入列、行坐标。
  input wire [1:0][31:0] i_decode_advance, // 除法解码的下一被除位置和下一余数。
  input wire [1:0][31:0] i_fast_coordinate, // 历史快速解码得到的输出列、行坐标。
  input wire [1:0][32:0] i_wrap_pixel_sum, // 输出行和卷积核换行需要保存的像素位移。
  input wire i_active_after_chunk, // 当前传输之后仍有有效输出列。
  input wire [31:0] i_addr, // 当前请求的字节地址。
  input wire i_address_position_valid, // 当前坐标和归约位置位于有效输入范围。
  input wire i_cache_hint_pending, // 缓存仍在等待预测提示。
  input wire [p_read_width-1:0] i_cache_rsp_data, // 缓存返回的当前数据字。
  input wire conv_im2col_pkg::conv_cfg_t i_cfg, // 待接收的卷积配置。
  input wire [63:0] i_cfg_input_bytes, // 计算得到的输入张量字节数。
  input wire i_cfg_ok, // 配置检查通过。
  input wire [31:0] i_cfg_positions, // 计算得到的输出位置总数。
  input wire [2:0] i_cfg_prepare_phase, // 配置计算和检查阶段。
  input wire i_cfg_ready, // 新卷积配置可被接收。
  input wire [31:0] i_cfg_red, // 计算得到的归约长度。
  input wire [31:0] i_cfg_sched_groups, // 待保存的调度通道组数。
  input wire i_cfg_valid, // 新卷积配置有效。
  input wire [31:0] i_channel_addr, // 当前输入位置的完整通道字节地址。
  input wire [p_chunk_width-1:0] i_chunk_count, // 当前输出传输包含的列数。
  input wire i_chunk_reaches_end, // 当前传输到达输出行末。
  input wire i_committing_saved_word_hit, // 已保存描述符命中准备阶段的数据字。
  input wire [p_prepared_tile_width-1:0] i_committing_tile, // 待接收分块的完整准备数据。
  input wire [1:0][16:0] i_coordinate_low_difference, // 坐标低位减去填充值的结果和借位。
  input wire [1:0][p_coord_width-1:0] i_coordinate_payload, // 当前操作需要保存的输入列、行坐标。
  input wire [1:0][32:0] i_coordinate_product_sum, // 坐标乘积相加后的列、行结果。
  input wire [4:0] i_current_q_div3, // 当前归约位置除以三的商。
  input wire [15:0] i_current_q_remainder, // 当前归约位置除以三的余数。
  input wire [2:0] i_decode_end_o_equal, // 三种除法解码对应的行末比较结果。
  input wire i_descriptor_padding, // 已保存描述符的填充判断。
  input wire [p_read_width-1:0] i_descriptor_word_data, // 描述符准备阶段保存的数据字。
  input wire i_finishing_tile, // 当前周期完成分块输出。
  input wire [31:0] i_group_address_sum, // 通道乘积加输入起始地址的结果。
  input wire i_group_end_o_equal, // 当前传输到达通道组末尾。
  input wire [5:0][15:0] i_group_range_channel, // 各运行位置对应的组内通道索引。
  input wire i_group_shape_o_valid, // 每组通道数可按位移计算商和余数。
  input wire [4:0] i_group_width_shift, // 每组通道数对应的二进制位移量。
  input wire i_history_limit_carry, // 历史位置上界低位运算产生进位。
  input wire [5:0] i_k_decode_value, // 三列卷积核的行列解码结果。
  input wire [15:0] i_kernel_column_payload, // 当前操作需要保存的卷积核列。
  input wire [15:0] i_kernel_decode_column, // 按配置掩码得到的卷积核列。
  input wire i_kernel_shape_o_valid, // 卷积核宽度可按位移计算商和余数。
  input wire i_prepared_reduction_valid, // 已完成的通道和卷积核坐标准备有效。
  input wire [31:0] i_prepared_tap, // 已准备的卷积核线性位置。
  input wire [15:0] i_prepared_channel, // 已准备的通道组内位置。
  input wire [15:0] i_prepared_kernel_y, // 已准备的卷积核行。
  input wire [15:0] i_prepared_kernel_x, // 已准备的卷积核列。
  input wire [4:0] i_kernel_width_shift, // 卷积核宽度对应的二进制位移量。
  input wire [32:0] i_next_q_current, // 当前传输之后的归约位置。
  input wire [31:0] i_next_row_addr, // 下一输出行起点的字节地址。
  input wire [p_count_width-1:0] i_next_row_idx, // 下一输出行索引。
  input wire i_next_row_last, // 下一输出行为分块最后一行。
  input wire i_next_row_padding, // 下一输出行起点使用填充值。
  input wire [31:0] i_next_row_pixel, // 下一输出行起点的线性像素索引。
  input wire i_next_tap_padding, // 下一卷积核位置使用填充值。
  input wire [1:0] i_p_cache_select, // 需要保存的输出位置历史项。
  input wire i_p_fast_valid, // 历史位置快速解码结果有效。
  input wire [31:0] i_pixel_payload, // 当前操作需要保存的线性像素索引。
  input wire [p_row_high_width-1:0] i_position_high_minus_one, // 计算得到的输出位置上限高位减一值。
  input wire i_pred_busy, // 后续使用预测器正在工作。
  input wire i_pred_done, // 后续使用预测已经完成。
  input wire [31:0] i_pred_rank, // 预测得到的后续使用次序。
  input wire i_pred_start, // 当前周期启动后续使用预测。
  input wire signed [32:0] i_row_pair_dx_sum, // 需要保存的相邻输出位置对列位移。
  input wire i_row_wrap, // 输出位置沿列推进时换行。
  input wire [1:0][47:0] i_shared_channel_product, // 共享乘法器返回的两项通道乘积。
  input wire [3:0][31:0] i_shared_coordinate_product, // 共享乘法器返回的四项坐标乘积。
  input wire i_stream_operation_accept, // 当前运行输出被接收。
  input wire i_stream_response_error, // 当前缓存响应返回错误。
  input wire i_tap_wrap, // 卷积核位置沿列推进时换行。
  input wire i_tile_commit, // 当前周期接收分块描述符。
  input wire i_wr_ready, // 当前输出数据可被接收。
  input wire i_wr_valid, // 当前输出数据有效。
  output wire [2:0][31:0] o_descriptor_index, // 分块起始输出位置、归约位置和卷积核位置。
  output wire [1:0][32:0] o_group_advance, // 连续分组和跨行分组的下一个位置。
  output wire [4:0][p_count_width-1:0] o_output_count, // 当前行列索引、分块行列数和有效列数。
  output wire [1:0][15:0] o_output_coordinate, // 当前输出位置的列、行坐标。
  output wire [3:0][15:0] o_kernel_coordinate, // 当前和初始卷积核位置的行、列坐标。
  output wire [1:0][31:0] o_group_base, // 当前卷积核位置和输出行的通道组地址。
  output wire [1:0][p_coord_width-1:0] o_input_coordinate, // 当前输入位置的列、行坐标。
  output wire [1:0][15:0] o_history_coordinate, // 历史输出位置的列、行坐标。
  output wire [1:0][32:0] o_wrap_dx, // 输出行和卷积核换行的有符号列位移。
  output wire [1:0][32:0] o_axis_pixels, // 输出行和卷积核换行的像素跨度。
  output wire [1:0][32:0] o_wrap_pixels, // 输出行和卷积核换行的有符号像素位移。
  output wire [1:0][31:0] o_step_bytes, // 输出位置和卷积核位置沿列推进的字节数。
  output wire [1:0][31:0] o_wrap_bytes, // 输出行和卷积核换行的字节位移。
  output wire [1:0][p_coord_width-1:0] o_row_coordinate, // 当前输出行起点的输入列、行坐标。
  output wire [2:0] o_coordinate_valid, // 行地址、当前坐标地址和行坐标的有效位。
  output wire [2:0][31:0] o_decode, // 除法解码的被除位置、商和余数。
  output wire [1:0][31:0] o_address_product, // 地址生成保存的像素乘积和通道乘积。
  output wire [1:0] o_address_step_phase, // 地址步长准备阶段。
  output wire conv_im2col_pkg::conv_cfg_t o_configuration, // 已保存的卷积配置。
  output wire [15:0] o_initial_channel, // 分块的初始通道索引。
  output wire o_configured, // 配置已经通过检查。
  output wire [1:0] o_coordinate_borrow, // 坐标减去填充值时的列、行借位。
  output wire [3:0][31:0] o_coordinate_product, // 坐标生成阶段保存的四个乘积。
  output wire [1:0][32:0] o_coordinate_sum, // 坐标生成阶段保存的列、行加法结果。
  output wire o_fragment_image_fits, // 输入片段能够保存在窗口缓存。
  output wire o_geometry_tile, // 当前分块使用几何预测。
  output wire [31:0] o_group_base_addr, // 输入像素对应的通道组起始地址。
  output wire [31:0] o_group_count, // 已保存的调度通道组数。
  output wire [31:0] o_history_position, // 最近一次解码的输出位置。
  output wire o_history_overflow, // 最近输出位置的上界计算产生进位。
  output wire o_history_position_valid, // 最近输出位置历史项有效。
  output wire [31:0] o_line_hint_rank, // 最近一次预测得到的后续使用次序。
  output wire o_line_hint_valid, // 最近一次预测返回的提示有效。
  output wire o_narrow_output, // 当前分块使用窄通道输出。
  output wire [3:0] o_history_valid, // 四个输出位置历史项的有效位。
  output wire o_padding, // 当前输出位置使用填充值。
  output wire o_past_active, // 当前列已经越过有效输出范围。
  output wire [31:0] o_pixel_index, // 当前输入像素的线性索引。
  output wire [31:0] o_position_count, // 配置中的输出位置总数。
  output wire [p_row_high_width-1:0] o_position_high_minus_one, // 输出位置上限高位减一结果。
  output wire [32:0] o_reduction_index, // 当前归约位置及最高进位。
  output wire [31:0] o_reduction_len, // 配置中的归约长度。
  output wire [31:0] o_row_base_addr, // 当前输出行起点的字节地址。
  output wire [31:0] o_row_base_pixel, // 当前输出行起点的线性像素索引。
  output wire o_row_last, // 当前输出行为分块最后一行。
  output wire signed [32:0] o_row_pair_dx, // 相邻输出位置对的有符号列位移。
  output wire [p_slot_width-1:0] o_slot, // 当前分块的目标存储槽。
  output wire [31:0] o_tensor_bytes, // 输入张量的字节数。
  output wire o_tile_done, // 分块输出完成脉冲。
  output wire [31:0] o_word_addr, // 已保存缓存字的字节地址。
  output wire [p_read_width-1:0] o_word_data, // 已保存的缓存字。
  output wire o_word_valid // 已保存缓存字有效。
);
  import conv_im2col_pkg::*;
  import conv_im2col_frontend_pkg::*;

  logic [1:0][31:0] o_address_product_int;
  logic [1:0] o_address_step_phase_int;
  logic [1:0][32:0] o_axis_pixels_int;
  conv_im2col_pkg::conv_cfg_t o_configuration_int;
  logic o_configured_int;
  logic [1:0] o_coordinate_borrow_int;
  logic [3:0][31:0] o_coordinate_product_int;
  logic [1:0][32:0] o_coordinate_sum_int;
  logic [2:0] o_coordinate_valid_int;
  logic [2:0][31:0] o_decode_int;
  logic [2:0][31:0] o_descriptor_index_int;
  logic o_fragment_image_fits_int;
  logic o_geometry_tile_int;
  logic [1:0][32:0] o_group_advance_int;
  logic [1:0][31:0] o_group_base_int;
  logic [31:0] o_group_base_addr_int;
  logic [31:0] o_group_count_int;
  logic [1:0][15:0] o_history_coordinate_int;
  logic o_history_overflow_int;
  logic [31:0] o_history_position_int;
  logic o_history_position_valid_int;
  logic [3:0] o_history_valid_int;
  logic [15:0] o_initial_channel_int;
  logic [1:0][p_coord_width-1:0] o_input_coordinate_int;
  logic [3:0][15:0] o_kernel_coordinate_int;
  logic [31:0] o_line_hint_rank_int;
  logic o_line_hint_valid_int;
  logic o_narrow_output_int;
  logic [1:0][15:0] o_output_coordinate_int;
  logic [4:0][p_count_width-1:0] o_output_count_int;
  logic o_padding_int;
  logic o_past_active_int;
  logic [31:0] o_pixel_index_int;
  logic [31:0] o_position_count_int;
  logic [p_row_high_width-1:0] o_position_high_minus_one_int;
  logic [32:0] o_reduction_index_int;
  logic [31:0] o_reduction_len_int;
  logic [31:0] o_row_base_addr_int;
  logic [31:0] o_row_base_pixel_int;
  logic [1:0][p_coord_width-1:0] o_row_coordinate_int;
  logic o_row_last_int;
  logic signed [32:0] o_row_pair_dx_int;
  logic [p_slot_width-1:0] o_slot_int;
  logic [1:0][31:0] o_step_bytes_int;
  logic [31:0] o_tensor_bytes_int;
  logic o_tile_done_int;
  logic [31:0] o_word_addr_int;
  logic [p_read_width-1:0] o_word_data_int;
  logic o_word_valid_int;
  logic [1:0][31:0] o_wrap_bytes_int;
  logic [1:0][32:0] o_wrap_dx_int;
  logic [1:0][32:0] o_wrap_pixels_int;
  localparam int p_prepared_count_w = p_count_width;
  localparam int p_prepared_slot_w = p_slot_width;
  localparam int p_prepared_coord_w = p_coord_width;
  `include "conv_im2col_prepared_tile.svh"
  prepared_tile_t prepared_tile;
  assign prepared_tile = i_committing_tile;

  logic [2:0] decode_equal;
  logic decode_clear, decode_advance, decode_wrap;
  // 解码索引和三个完整目标共享分组比较结构，各运行过程直接使用完成资格。
  for (genvar target_index = 0; target_index < 3; target_index++) begin : g_decode_match
    conv_descriptor_match #(.p_width(32), .p_preserve_groups(1'b1)) u_match (
      .i_a(o_decode_int[0]), .i_b(o_descriptor_index_int[target_index]), .o_equal(decode_equal[target_index])
    );
  end
  logic [1:0][32:0] configuration_wrap_difference;
  // 配置阶段的完整回绕减法按低段借位和高段候选并行计算。
  conv_runtime_wrap_difference u_row_wrap_difference (
    .i_step(o_configuration_int.stride_w), .i_span(o_wrap_dx_int[0]),
    .o_difference(configuration_wrap_difference[0])
  );
  conv_runtime_wrap_difference u_tap_wrap_difference (
    .i_step(o_configuration_int.dilation_w), .i_span(o_wrap_dx_int[1]),
    .o_difference(configuration_wrap_difference[1])
  );

  // 六个坐标字段按输出列、输出行、当前核行、当前核列、初始核行和初始核列排列。
  logic [5:0] descriptor_coordinate_write, stream_coordinate_write, state_coordinate_write;
  logic [5:0][15:0] descriptor_coordinate_data, stream_coordinate_data, state_coordinate_data;
  logic [5:0] coordinate_write;
  logic [5:0][15:0] coordinate_data;
  logic tile_control_known, stream_control_known;

  // 候选值与字段资格独立于晚到的提交、输出接收信号，末级只选择完整候选。
  always_comb begin
    descriptor_coordinate_write = '0;
    descriptor_coordinate_data = '0;
    descriptor_coordinate_data[0] = prepared_tile.output_x;
    descriptor_coordinate_data[1] = prepared_tile.output_y;
    descriptor_coordinate_data[2] = 16'(prepared_tile.kernel_y);
    descriptor_coordinate_data[3] = i_kernel_column_payload;
    descriptor_coordinate_data[4] = 16'(prepared_tile.kernel_y);
    descriptor_coordinate_data[5] = 16'(prepared_tile.kernel_x);
    if (prepared_tile.invalid) begin
    end else if (prepared_tile.fast) begin
      descriptor_coordinate_write[5:2] = '1;
      if (prepared_tile.output_position_update) descriptor_coordinate_write[1:0] = '1;
    end

    stream_coordinate_write = '0;
    stream_coordinate_data = '0;
    if (i_chunk_reaches_end) begin
      if (o_row_last_int) begin
      end else begin
        stream_coordinate_write[3:2] = '1;
        stream_coordinate_data[2] = 16'(32'(o_kernel_coordinate_int[2]));
        stream_coordinate_data[3] = i_kernel_column_payload;
        stream_coordinate_write[0] = 1'b1;
        if (i_row_wrap) begin
          stream_coordinate_write[1] = 1'b1;
          stream_coordinate_data[0] = 16'd0;
          stream_coordinate_data[1] = 16'(32'(o_output_coordinate_int[1]) + 1);
        end else stream_coordinate_data[0] = 16'(32'(o_output_coordinate_int[0]) + 1);
      end
    end else begin
      if (o_past_active_int || !i_active_after_chunk) begin
      end else if (i_group_end_o_equal) begin
        stream_coordinate_write[3] = 1'b1;
        stream_coordinate_data[3] = i_kernel_column_payload;
        if (i_tap_wrap) begin
          stream_coordinate_write[2] = 1'b1;
          stream_coordinate_data[2] = 16'(32'(o_kernel_coordinate_int[0]) + 1);
        end
      end
    end
  end

  // 四态控制保持顺序 case 的匹配规则；二态综合时两项完整性资格均为常量一。
  always_comb begin
    tile_control_known = 1'b0;
    stream_control_known = 1'b0;
    case (i_tile_commit)
      1'b0, 1'b1: tile_control_known = 1'b1;
      default: ;
    endcase
    case (i_stream_operation_accept)
      1'b0, 1'b1: stream_control_known = 1'b1;
      default: ;
    endcase
    // 状态候选保持原有先后顺序，空操作状态同样阻止后续状态写入坐标。
    state_coordinate_write = '0;
    state_coordinate_data = '0;
    case (1'b1)
      (i_state[$clog2(DESCRIPTOR_CHECK)] && tile_control_known && stream_control_known): ;
      (tile_control_known && (i_state[$clog2(WAIT_WORD)] ||
                             i_state[$clog2(STREAM)] || i_state[$clog2(ZERO_STREAM)])): ;
      i_state[$clog2(P_HISTORY)]: ;
      i_state[$clog2(P_DECODE)]: if (i_p_fast_valid) begin
        state_coordinate_write[1:0] = '1;
        state_coordinate_data[0] = 16'(i_fast_coordinate[0]);
        state_coordinate_data[1] = 16'(i_fast_coordinate[1]);
      end
      i_state[$clog2(P_START)]: ;
      i_state[$clog2(P_WAIT)]: if (decode_equal[0]) begin
        state_coordinate_write[1:0] = '1;
        state_coordinate_data[0] = 16'(o_decode_int[2]);
        state_coordinate_data[1] = 16'(o_decode_int[1]);
      end
      i_state[$clog2(Q_DECODE)]: ;
      i_state[$clog2(Q_START)]: ;
      i_state[$clog2(Q_WAIT)]: ;
      i_state[$clog2(K_DECODE)]: begin
        if (i_prepared_reduction_valid) begin
          state_coordinate_write[5:2] = '1;
          state_coordinate_data[2] = i_prepared_kernel_y;
          state_coordinate_data[3] = i_prepared_kernel_x;
          state_coordinate_data[4] = i_prepared_kernel_y;
          state_coordinate_data[5] = i_prepared_kernel_x;
        end else if (i_kernel_shape_o_valid) begin
          state_coordinate_write[5:2] = '1;
          state_coordinate_data[2] = 16'(o_descriptor_index_int[2] >> i_kernel_width_shift);
          state_coordinate_data[3] = i_kernel_column_payload;
          state_coordinate_data[4] = 16'(o_descriptor_index_int[2] >> i_kernel_width_shift);
          state_coordinate_data[5] = i_kernel_decode_column;
        end else if (o_configuration_int.kernel_w == 3 && o_descriptor_index_int[2] < 9) begin
          state_coordinate_write[5:2] = '1;
          state_coordinate_data[2] = 16'(i_k_decode_value[5:2]);
          state_coordinate_data[3] = i_kernel_column_payload;
          state_coordinate_data[4] = 16'(i_k_decode_value[5:2]);
          state_coordinate_data[5] = 16'(i_k_decode_value[1:0]);
        end
      end
      i_state[$clog2(K_START)]: ;
      i_state[$clog2(K_WAIT)]: if (decode_equal[2]) begin
        state_coordinate_write[5:2] = '1;
        state_coordinate_data[2] = 16'(o_decode_int[1]);
        state_coordinate_data[3] = i_kernel_column_payload;
        state_coordinate_data[4] = 16'(o_decode_int[1]);
        state_coordinate_data[5] = 16'(o_decode_int[2]);
      end
      default: ;
    endcase
  end

  conv_runtime_coordinate_select u_coordinate_select (
    .i_cfg_write(i_cfg_valid && i_cfg_ready),
    .i_tile_commit(i_tile_commit),
    .i_stream_error(i_stream_response_error),
    .i_stream_accept(i_stream_operation_accept),
    .i_descriptor_write(descriptor_coordinate_write),
    .i_descriptor_data(descriptor_coordinate_data),
    .i_stream_write(stream_coordinate_write),
    .i_stream_data(stream_coordinate_data),
    .i_state_write(state_coordinate_write),
    .i_state_data(state_coordinate_data),
    .o_write(coordinate_write),
    .o_data(coordinate_data)
  );

  // 使用既有寄存边沿保存各坐标，停顿及空操作保留原值。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      o_output_coordinate_int <= '0;
      o_kernel_coordinate_int <= '0;
    end else begin
      for (int field_index = 0; field_index < 2; field_index++) begin
        if (coordinate_write[field_index]) o_output_coordinate_int[field_index] <= coordinate_data[field_index];
      end
      for (int field_index = 0; field_index < 4; field_index++) begin
        if (coordinate_write[field_index+2]) o_kernel_coordinate_int[field_index] <= coordinate_data[field_index+2];
      end
    end
  end

  // 配置准备与描述符提交共用分组位置寄存器，配置接收优先阻止同周期提交。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      o_group_advance_int <= '0;
    end else begin
      if (i_cfg_prepare_phase == 3'd1) begin
        o_group_advance_int <= i_initial_group;
      end
      case (1'b1)
        (i_cfg_valid && i_cfg_ready): ;
        i_tile_commit: if (!prepared_tile.invalid) begin
          o_group_advance_int[0] <= prepared_tile.next_group;
          o_group_advance_int[1] <= prepared_tile.skip_group;
        end
        default: ;
      endcase
    end
  end

  // 保存前端配置、描述符和坐标状态。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      o_configuration_int <= '0;
      o_configured_int <= 0;
      o_tile_done_int <= 0;
      o_fragment_image_fits_int <= 0;
      o_reduction_len_int <= 0;
      o_position_count_int <= 0;
      o_tensor_bytes_int <= 0;
      o_position_high_minus_one_int <= '1;
      o_descriptor_index_int[0] <= 0;
      o_descriptor_index_int[1] <= 0;
      o_descriptor_index_int[2] <= 0;
      o_output_count_int[0] <= 0;
      o_output_count_int[1] <= 0;
      o_output_count_int[2] <= 0;
      o_output_count_int[3] <= p_count_width'(p_size);
      o_output_count_int[4] <= 0;
      o_row_last_int <= 1'b0;
      o_past_active_int <= 1'b1;
      o_narrow_output_int <= 1'b0;
      o_initial_channel_int <= 16'(0);
      o_group_base_int[0] <= 0;
      o_group_base_int[1] <= 0;
      o_reduction_index_int <= 0;
      o_input_coordinate_int[0] <= p_coord_width'(0);
      o_input_coordinate_int[1] <= p_coord_width'(0);
      o_pixel_index_int <= 32'(0);
      o_padding_int <= 0;
      o_word_data_int <= 0;
      o_word_addr_int <= 0;
      o_word_valid_int <= 0;
      o_slot_int <= 0;
      o_group_count_int <= 0;
      o_geometry_tile_int <= 0;
      o_line_hint_valid_int <= 0;
      o_line_hint_rank_int <= 32'hffff_ffff;
      o_history_valid_int <= 0;
      o_history_position_valid_int <= 0;
      o_history_position_int <= 0;
      o_history_overflow_int <= 0;
      o_history_coordinate_int[1] <= 0;
      o_history_coordinate_int[0] <= 0;
      o_address_step_phase_int <= 0;
      o_wrap_dx_int[0] <= 33'(0);
      o_wrap_dx_int[1] <= 33'(0);
      o_row_pair_dx_int <= 0;
      o_axis_pixels_int[0] <= 33'(0);
      o_axis_pixels_int[1] <= 33'(0);
      o_wrap_pixels_int[0] <= 33'(0);
      o_wrap_pixels_int[1] <= 33'(0);
      o_step_bytes_int[0] <= 0;
      o_step_bytes_int[1] <= 0;
      o_wrap_bytes_int[0] <= 0;
      o_wrap_bytes_int[1] <= 0;
      o_coordinate_valid_int[0] <= 0;
      o_coordinate_valid_int[1] <= 0;
      o_coordinate_valid_int[2] <= 0;
      o_row_coordinate_int[0] <= p_coord_width'(0);
      o_row_coordinate_int[1] <= p_coord_width'(0);
      o_row_base_pixel_int <= 32'(0);
      o_row_base_addr_int <= 0;
    end else begin
      o_tile_done_int <= i_finishing_tile;
      // 检查周期保存数据字与填充状态，同周期输出推进可以继续更新下一运行位置。
      if (i_descriptor_check) begin
        o_padding_int <= i_descriptor_padding;
        if (i_committing_saved_word_hit) begin
          o_word_data_int <= i_descriptor_word_data;
          o_word_addr_int <= {i_addr[31:p_word_shift], {p_word_shift{1'b0}}};
          o_word_valid_int <= 1'b1;
        end
      end
      if (i_state[$clog2(WAIT_WORD)] && i_wr_valid && i_wr_ready) begin
        o_word_data_int <= i_cache_rsp_data;
        o_word_addr_int <= {i_addr[31:p_word_shift],{p_word_shift{1'b0}}};
        o_word_valid_int <= 1;
      end
      if (o_address_step_phase_int==2) begin
        o_row_pair_dx_int <= i_row_pair_dx_sum;
        o_wrap_pixels_int[0] <= i_wrap_pixel_sum[0];
        o_wrap_pixels_int[1] <= i_wrap_pixel_sum[1];
        o_address_step_phase_int <= 1;
      end else if (o_address_step_phase_int==1) begin
        o_address_step_phase_int <= 3;
      end else if (o_address_step_phase_int==3) begin
        o_wrap_bytes_int[0] <= i_shared_channel_product[0][31:0] << o_configuration_int.input_s16;
        o_wrap_bytes_int[1] <= i_shared_channel_product[1][31:0] << o_configuration_int.input_s16;
        o_address_step_phase_int <= 0;
      end
      if (i_cfg_prepare_phase == 3'd1) begin
        o_axis_pixels_int[0] <= {1'b0, i_shared_coordinate_product[3]};
      end
      if (i_cfg_prepare_phase == 3'd2) begin
        // 先保存无符号乘积，下一阶段计算有符号回绕位移。
        o_wrap_dx_int[0] <= {1'b0, i_shared_coordinate_product[0]};
        o_wrap_dx_int[1] <= {1'b0, i_shared_coordinate_product[1]};
        o_axis_pixels_int[1] <= {1'b0, i_shared_coordinate_product[2]};
        o_step_bytes_int[0] <= i_shared_coordinate_product[3] << o_configuration_int.input_s16;
      end
      if (i_cfg_prepare_phase==3) begin
        o_wrap_dx_int[0] <= configuration_wrap_difference[0];
        o_wrap_dx_int[1] <= configuration_wrap_difference[1];
        o_step_bytes_int[1] <= i_shared_coordinate_product[3] << o_configuration_int.input_s16;
        o_address_step_phase_int <= 2'd2;
      end
      if (i_cfg_prepare_phase==4) begin
        o_configured_int <= i_cfg_ok;
        o_reduction_len_int <= 32'(i_cfg_red);
        o_position_count_int <= i_cfg_positions;
        o_tensor_bytes_int <= 32'(i_cfg_input_bytes);
        // 配置边沿同时保存位置上限及其高位减一值，供低位进位时比较。
        o_position_high_minus_one_int <= i_position_high_minus_one;
        o_fragment_image_fits_int <= p_cache_ways>=2 &&
          i_cfg_input_bytes <= ((64'(o_configuration_int.input_c)<<o_configuration_int.input_s16)<<$clog2(p_cache_sets));
      end
      if (i_pred_done) begin o_line_hint_valid_int <= 1;
      o_line_hint_rank_int <= i_pred_rank;end
      if (i_pred_start) o_line_hint_valid_int <= 0;
      // 配置、描述符提交与各运行状态互斥选择，公共写条件只参与末级组合。
      unique case (1'b1)
        (i_cfg_valid && i_cfg_ready): begin
       o_configuration_int <= i_cfg;
       o_configured_int <= 0;
        o_word_valid_int <= 0;
        o_reduction_len_int <= 0;
        o_fragment_image_fits_int <= 0;
        o_position_count_int <= 0;
        o_tensor_bytes_int <= 0;
        o_position_high_minus_one_int <= '1;
        o_group_count_int <= i_cfg_sched_groups;
        o_geometry_tile_int <= 0;
        o_line_hint_valid_int <= 0;
        o_history_valid_int <= 0;
        o_history_position_valid_int <= 0;
        o_address_step_phase_int <= 2'd0;
        o_coordinate_valid_int[0] <= 0;
        o_coordinate_valid_int[1] <= 0;
        o_coordinate_valid_int[2] <= 0;
        end
        i_tile_commit: begin
        if (prepared_tile.invalid) begin
        end else begin
          o_descriptor_index_int[0] <= prepared_tile.position;
          o_descriptor_index_int[1] <= prepared_tile.reduction;
          o_reduction_index_int <= {1'b0,prepared_tile.reduction};
          o_row_last_int <= prepared_tile.rows == p_count_width'(1);
          o_output_count_int[2] <= prepared_tile.rows;
          o_output_count_int[3] <= prepared_tile.columns;
          o_output_count_int[4] <= prepared_tile.active_columns;
          o_past_active_int <= 1'b0;
          o_output_count_int[0] <= 0;
          o_output_count_int[1] <= 0;
          o_slot_int <= prepared_tile.slot;
          o_narrow_output_int <= prepared_tile.narrow_output;
          o_coordinate_valid_int[0] <= 0;
          o_coordinate_valid_int[1] <= 0;
          o_coordinate_valid_int[2] <= 0;
          o_geometry_tile_int <= prepared_tile.geometry;
          if (prepared_tile.fast) begin
            o_descriptor_index_int[2] <= prepared_tile.tap;
            o_initial_channel_int <= 16'(prepared_tile.channel);
            o_input_coordinate_int[0] <= i_coordinate_payload[0];
            o_input_coordinate_int[1] <= i_coordinate_payload[1];
            o_pixel_index_int <= i_pixel_payload;
            if (!p_register_descriptor) o_padding_int <= prepared_tile.padding;
            o_group_base_int[0] <= i_group_payload[0];
            o_group_base_int[1] <= i_group_payload[1];
            o_coordinate_valid_int[0] <= 1;
            o_coordinate_valid_int[1] <= 1;
            o_coordinate_valid_int[2] <= 1;
            o_row_coordinate_int[0] <= prepared_tile.input_x;
            o_row_coordinate_int[1] <= prepared_tile.input_y;
            o_row_base_pixel_int <= prepared_tile.pixel;
            o_row_base_addr_int <= prepared_tile.address;
          end
        end
        end
        i_stream_response_error: begin
        end
        i_stream_operation_accept: begin
          // 行推进和内核推进分别确定字段写入资格。
          if (i_stream_update[0] || i_stream_update[2]) begin
            o_input_coordinate_int[0] <= i_coordinate_payload[0];
            o_input_coordinate_int[1] <= i_coordinate_payload[1];
          end
          if (i_stream_update[1] || i_stream_update[3]) begin
            o_pixel_index_int <= i_pixel_payload;
            o_group_base_int[0] <= i_group_payload[0];
          end
          if (i_stream_update[1]) begin
            o_padding_int <= i_next_row_padding;
            o_group_base_int[1] <= i_group_payload[1];
          end else if (i_stream_update[3]) o_padding_int <= i_next_tap_padding;
          if (i_chunk_reaches_end) begin
            // o_tile_done 已由 i_finishing_tile 直接驱动，此处仅在非末行时推进下一行状态。
            if (!o_row_last_int) begin
              o_output_count_int[0] <= i_next_row_idx;
              o_row_last_int <= i_next_row_last;
              o_output_count_int[1] <= 0;
              o_reduction_index_int <= {1'b0,o_descriptor_index_int[1]};
               o_past_active_int <= 1'b0;
              if (o_coordinate_valid_int[0] && !o_geometry_tile_int) begin
                 o_coordinate_valid_int[1] <= 1;
                o_row_coordinate_int[0] <= p_coord_width'(i_next_row_coordinate[0]);
                o_row_coordinate_int[1] <= p_coord_width'(i_next_row_coordinate[1]);
                o_row_base_pixel_int <= 32'(i_next_row_pixel);
                o_row_base_addr_int <= i_next_row_addr;
              end else if (o_coordinate_valid_int[2]) begin
                o_row_coordinate_int[0] <= i_next_row_coordinate[0];
                o_row_coordinate_int[1] <= i_next_row_coordinate[1];
                o_coordinate_valid_int[0] <= 0;
                o_coordinate_valid_int[1] <= 0;
              end else begin o_coordinate_valid_int[0] <= 0;end
            end
          end else begin
            o_output_count_int[1] <= o_output_count_int[1]+p_count_width'(i_chunk_count);
            o_reduction_index_int <= i_next_q_current;
            // 填充列同样推进计数，保留原有定宽减法的回绕结果。
             // 仅在写入握手时推进；到达有效尾部后保持，直到下一行或描述符。
             o_past_active_int <= o_past_active_int || !i_active_after_chunk;
             if (o_past_active_int || !i_active_after_chunk) begin
             end
            else if (i_group_end_o_equal) begin
              if (o_coordinate_valid_int[1]) begin
              end else o_coordinate_valid_int[1] <= 0;
            end
          end
        end
        (i_state[$clog2(DESCRIPTOR_CHECK)] && !i_tile_commit && !i_stream_operation_accept): ;
        (!i_tile_commit && i_stream_response_error !== 1'b1 && i_stream_operation_accept !== 1'b1 &&
          (i_state[$clog2(WAIT_WORD)] || i_state[$clog2(STREAM)] || i_state[$clog2(ZERO_STREAM)])): ;
        i_state[$clog2(P_HISTORY)]: ;
        i_state[$clog2(P_DECODE)]: if (i_p_fast_valid) begin
          o_history_position_valid_int <= 1;
          o_history_position_int <= o_descriptor_index_int[0];
          o_history_overflow_int <= (&o_descriptor_index_int[0][31:16]) && i_history_limit_carry;
          o_history_coordinate_int[1] <= 16'(i_fast_coordinate[1]);
          o_history_coordinate_int[0] <= 16'(i_fast_coordinate[0]);
          o_history_valid_int[i_p_cache_select] <= 1;
        end
        i_state[$clog2(P_START)]: ;
        i_state[$clog2(P_WAIT)]: if (decode_equal[0]) begin
          o_history_position_valid_int <= 1;
          o_history_position_int <= o_descriptor_index_int[0];
          o_history_overflow_int <= (&o_descriptor_index_int[0][31:16]) && i_history_limit_carry;
          o_history_coordinate_int[1] <= 16'(o_decode_int[1]);
          o_history_coordinate_int[0] <= 16'(o_decode_int[2]);
          o_history_valid_int[i_p_cache_select] <= 1;
        end
        i_state[$clog2(Q_DECODE)]: begin
          if (i_prepared_reduction_valid) begin
            o_descriptor_index_int[2] <= i_prepared_tap;
            o_initial_channel_int <= i_prepared_channel;
          end else if (o_descriptor_index_int[1]==0) begin
            o_descriptor_index_int[2] <= 0;
            o_initial_channel_int <= 16'(0);
          end
          else if (i_group_shape_o_valid) begin
            o_descriptor_index_int[2] <= o_descriptor_index_int[1] >> i_group_width_shift;
            // 通道余数与分组范围准备共用已经保存的配置掩码。
            o_initial_channel_int <= i_group_range_channel[2];
          end else if (o_configuration_int.group_c==3 && o_descriptor_index_int[1]<27) begin
            o_descriptor_index_int[2] <= 32'(i_current_q_div3);
            o_initial_channel_int <= i_current_q_remainder;
          end
        end
        i_state[$clog2(Q_START)]: ;
        i_state[$clog2(Q_WAIT)]: if (decode_equal[1]) begin
          o_descriptor_index_int[2] <= o_decode_int[1];
          o_initial_channel_int <= 16'(o_decode_int[2]);
        end
        i_state[$clog2(K_DECODE)]: ;
        i_state[$clog2(K_START)]: ;
        i_state[$clog2(K_WAIT)]: ;
        i_state[$clog2(COORD)]: begin
          o_coordinate_valid_int[1] <= 0;
        end
        i_state[$clog2(COORD_SUM)]: ;
        i_state[$clog2(COORD_BORROW)]: ;
        i_state[$clog2(COORD_PAD)]: begin
          o_input_coordinate_int[0] <= i_coordinate_payload[0];
          o_input_coordinate_int[1] <= i_coordinate_payload[1];
        end
        i_state[$clog2(ADDRESS)]: begin
          if (o_output_count_int[1]==0) begin
            o_coordinate_valid_int[2] <= 1;
            o_row_coordinate_int[0] <= o_input_coordinate_int[0];
            o_row_coordinate_int[1] <= o_input_coordinate_int[1];
          end
          if (!i_address_position_valid) begin
            o_padding_int <= 1;
          end else if (!o_geometry_tile_int || o_output_count_int[1]!=0 || (!i_pred_busy && !i_cache_hint_pending)) begin
            o_padding_int <= 0;
          end
        end
        i_state[$clog2(ADDRESS_PIXEL)]: begin
          o_pixel_index_int <= i_pixel_payload;
        end
        i_state[$clog2(ADDRESS_PRODUCT)]: ;
        i_state[$clog2(ADDRESS_MERGE)]: ;
        i_state[$clog2(ADDRESS_BASE)]: ;
        i_state[$clog2(ADDRESS_CHANNEL)]: begin
          o_group_base_int[0] <= i_group_payload[0];
          o_coordinate_valid_int[1] <= 1;
          if (o_output_count_int[1]==0) begin
            o_coordinate_valid_int[0] <= 1;
            o_row_coordinate_int[0] <= o_input_coordinate_int[0];
            o_row_coordinate_int[1] <= o_input_coordinate_int[1];
            o_row_base_pixel_int <= o_pixel_index_int;
            o_row_base_addr_int <= i_channel_addr;
            o_group_base_int[1] <= i_group_payload[1];
          end
        end
        i_state[$clog2(ADDRESS_MATCH)]: begin
          o_padding_int <= !i_address_position_valid;
        end
        i_state[$clog2(FETCH)]: ;
        (i_state[$clog2(IDLE)] && !(i_cfg_valid && i_cfg_ready) && !i_tile_commit): ;
        default: begin o_configured_int <= 0;  end
      endcase
    end
  end
  // 三种解码保留原有状态优先级，共用计数和余数更新数据通路。
  always_comb begin
    decode_clear = 1'b0;
    decode_advance = 1'b0;
    decode_wrap = 1'b0;
    case (1'b1)
      (i_cfg_valid && i_cfg_ready): ;
      i_tile_commit: ;
      (!i_tile_commit && (i_state[$clog2(WAIT_WORD)] || i_state[$clog2(STREAM)] ||
                         i_state[$clog2(ZERO_STREAM)])): ;
      i_state[$clog2(P_DECODE)]: ;
      i_state[$clog2(P_START)]: decode_clear = 1'b1;
      i_state[$clog2(P_WAIT)]: if (decode_equal[0]) begin end else begin
        decode_advance = 1'b1; decode_wrap = i_decode_end_o_equal[0];
      end
      i_state[$clog2(Q_DECODE)]: ;
      i_state[$clog2(Q_START)]: decode_clear = 1'b1;
      i_state[$clog2(Q_WAIT)]: if (decode_equal[1]) begin end else begin
        decode_advance = 1'b1; decode_wrap = i_decode_end_o_equal[1];
      end
      i_state[$clog2(K_DECODE)]: ;
      i_state[$clog2(K_START)]: decode_clear = 1'b1;
      i_state[$clog2(K_WAIT)]: if (decode_equal[2]) begin end else begin
        decode_advance = 1'b1; decode_wrap = i_decode_end_o_equal[2];
      end
      default: ;
    endcase
  end
  // 解码计数与坐标运算由运行状态保护，复位期间保持数据寄存器。
  always_ff @(posedge clk) begin
    if (!rst_n) begin
    end else begin
      if (decode_clear) begin
        o_decode_int[0] <= 0;
        o_decode_int[1] <= 0;
        o_decode_int[2] <= 0;
      end else if (decode_advance) begin
        o_decode_int[0] <= i_decode_advance[0];
        if (decode_wrap) begin
          o_decode_int[2] <= 0;
          o_decode_int[1] <= o_decode_int[1] + 1;
        end else o_decode_int[2] <= i_decode_advance[1];
      end
      unique case (1'b1)
        (i_cfg_valid && i_cfg_ready): ;
        i_tile_commit: ;
        (!i_tile_commit && (i_state[$clog2(WAIT_WORD)] || i_state[$clog2(STREAM)] ||
                          i_state[$clog2(ZERO_STREAM)])): ;
        i_state[$clog2(P_DECODE)]: ;
        i_state[$clog2(P_START)]: ;
        i_state[$clog2(P_WAIT)]: ;
        i_state[$clog2(Q_DECODE)]: ;
        i_state[$clog2(Q_START)]: ;
        i_state[$clog2(Q_WAIT)]: ;
        i_state[$clog2(K_DECODE)]: ;
        i_state[$clog2(K_START)]: ;
        i_state[$clog2(K_WAIT)]: ;
        i_state[$clog2(COORD)]: begin
          o_coordinate_product_int <= i_shared_coordinate_product;
        end
        i_state[$clog2(COORD_SUM)]: begin
          o_coordinate_sum_int <= i_coordinate_product_sum;
        end
        i_state[$clog2(COORD_BORROW)]: begin
          for (int axis = 0; axis < 2; axis++) begin
            o_coordinate_sum_int[axis][15:0] <= i_coordinate_low_difference[axis][15:0];
            o_coordinate_borrow_int[axis] <= i_coordinate_low_difference[axis][16];
          end
        end
        i_state[$clog2(COORD_PAD)]: ;
        i_state[$clog2(ADDRESS)]: begin
          if (!i_address_position_valid) begin
          end else if (!o_geometry_tile_int || o_output_count_int[1] != 0 || (!i_pred_busy && !i_cache_hint_pending)) begin
            o_address_product_int[0] <= i_shared_coordinate_product[0];
          end
        end
        i_state[$clog2(ADDRESS_PIXEL)]: ;
        i_state[$clog2(ADDRESS_MERGE)]: o_address_product_int[1] <= i_shared_channel_product[0][31:0];
        i_state[$clog2(ADDRESS_BASE)]: o_group_base_addr_int <= i_group_address_sum;
        i_state[$clog2(ADDRESS_CHANNEL)]: ;
        i_state[$clog2(FETCH)]: ;
        default: ;
      endcase
    end
  end

  assign o_address_product = o_address_product_int;
  assign o_address_step_phase = o_address_step_phase_int;
  assign o_axis_pixels = o_axis_pixels_int;
  assign o_configuration = o_configuration_int;
  assign o_configured = o_configured_int;
  assign o_coordinate_borrow = o_coordinate_borrow_int;
  assign o_coordinate_product = o_coordinate_product_int;
  assign o_coordinate_sum = o_coordinate_sum_int;
  assign o_coordinate_valid = o_coordinate_valid_int;
  assign o_decode = o_decode_int;
  assign o_descriptor_index = o_descriptor_index_int;
  assign o_fragment_image_fits = o_fragment_image_fits_int;
  assign o_geometry_tile = o_geometry_tile_int;
  assign o_group_advance = o_group_advance_int;
  assign o_group_base = o_group_base_int;
  assign o_group_base_addr = o_group_base_addr_int;
  assign o_group_count = o_group_count_int;
  assign o_history_coordinate = o_history_coordinate_int;
  assign o_history_overflow = o_history_overflow_int;
  assign o_history_position = o_history_position_int;
  assign o_history_position_valid = o_history_position_valid_int;
  assign o_history_valid = o_history_valid_int;
  assign o_initial_channel = o_initial_channel_int;
  assign o_input_coordinate = o_input_coordinate_int;
  assign o_kernel_coordinate = o_kernel_coordinate_int;
  assign o_line_hint_rank = o_line_hint_rank_int;
  assign o_line_hint_valid = o_line_hint_valid_int;
  assign o_narrow_output = o_narrow_output_int;
  assign o_output_coordinate = o_output_coordinate_int;
  assign o_output_count = o_output_count_int;
  assign o_padding = o_padding_int;
  assign o_past_active = o_past_active_int;
  assign o_pixel_index = o_pixel_index_int;
  assign o_position_count = o_position_count_int;
  assign o_position_high_minus_one = o_position_high_minus_one_int;
  assign o_reduction_index = o_reduction_index_int;
  assign o_reduction_len = o_reduction_len_int;
  assign o_row_base_addr = o_row_base_addr_int;
  assign o_row_base_pixel = o_row_base_pixel_int;
  assign o_row_coordinate = o_row_coordinate_int;
  assign o_row_last = o_row_last_int;
  assign o_row_pair_dx = o_row_pair_dx_int;
  assign o_slot = o_slot_int;
  assign o_step_bytes = o_step_bytes_int;
  assign o_tensor_bytes = o_tensor_bytes_int;
  assign o_tile_done = o_tile_done_int;
  assign o_word_addr = o_word_addr_int;
  assign o_word_data = o_word_data_int;
  assign o_word_valid = o_word_valid_int;
  assign o_wrap_bytes = o_wrap_bytes_int;
  assign o_wrap_dx = o_wrap_dx_int;
  assign o_wrap_pixels = o_wrap_pixels_int;
endmodule

`default_nettype wire
