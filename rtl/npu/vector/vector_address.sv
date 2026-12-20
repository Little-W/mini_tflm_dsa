// -----------------------------------------------------------------------------
// 模块文件: vector_address.sv
// 功能说明: 向量引擎窗口坐标、步长与访存地址生成单元
// -----------------------------------------------------------------------------
`default_nettype none
// ============================================================================
// Consolidated from: rtl/npu/conv/vector/address/vector_coordinate_bound.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// 检查有符号图像坐标是否非负且严格小于十六位图像尺寸。
module vector_coordinate_bound #(
  parameter int p_coord_width = 34
) (
  input wire signed [p_coord_width-1:0] i_coordinate, // 待检查的有符号图像坐标。
  input wire [15:0] i_limit, // 该坐标方向的图像尺寸。
  output wire o_in_bounds // 坐标非负且严格小于图像尺寸。
);
  assign o_in_bounds = (i_coordinate[p_coord_width-1:16] == '0) && (i_coordinate[15:0] < i_limit);
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/vector/address/vector_address_helpers.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0

// Consolidated single-caller domain helper modules (6 modules).

// --- vector_window_bounds.sv ---
// 检查窗口左上角坐标是否落在输入图像范围内（非负且严格小于宽高）。
module vector_window_bounds #(
  parameter int p_coord_width = 34
) (
  input wire signed [p_coord_width-1:0] i_x, // 窗口左上角的有符号列坐标。
  input wire signed [p_coord_width-1:0] i_y, // 窗口左上角的有符号行坐标。
  input wire [15:0] i_width, // 输入图像的列数。
  input wire [15:0] i_height, // 输入图像的行数。
  output wire o_in_bounds // 横纵坐标均落在输入图像范围内。
);
  assign o_in_bounds = (i_x[p_coord_width-1:16] == '0) && (i_y[p_coord_width-1:16] == '0) &&
      (i_x[15:0] < i_width) && (i_y[15:0] < i_height);
endmodule

// --- vector_window_request_qualify.sv ---
// 汇合已完成范围检查的空闲槽位资格和本拍释放资格，生成窗口请求有效信号。
module vector_window_request_qualify (
  input wire i_idle, // 当前槽位空闲且满足请求条件。
  input wire i_release_enabled, // 当前槽位允许在计算发射后立即接收请求。
  input wire i_release, // 当前计算发射并释放对应槽位。
  output wire o_valid // 空闲或同拍释放的槽位可以发送窗口请求。
);
  assign o_valid = i_idle || (i_release_enabled && i_release);
endmodule

// --- vector_read_address_add.sv ---
// 三个无符号地址分量相加，完整保留三十四位结果。
module vector_read_address_add #(
  parameter bit p_preserve_groups = 1'b1
) (
  input wire clk, // 保留的时钟接口。
  input wire [31:0] i_base, // 读取范围的字节基址。
  input wire [31:0] i_offset, // 读取位置相对基址的字节偏移。
  input wire [16:0] i_channel, // 本次读取通道的字节偏移（支持 S16 移位后 17 位偏移）。
  output wire [31:0] o_address, // 三个地址分量相加后的低三十二位。
  output wire [1:0] o_carry // 完整地址和超出三十二位的两位高位。
);
  assign {o_carry, o_address} = {2'b00, i_base} + {2'b00, i_offset} + {17'd0, i_channel};
  wire _unused_vraa = &{1'b0, clk, p_preserve_groups};
endmodule

// --- vector_read_address_select.sv ---
// 选择普通读取、Softmax 查表和池化读取的完整地址分量。
// 候选分量并行准备，末级按查表、池化、普通读取的次序选择，保留四态 if 语义。
module vector_read_address_select (
  input wire i_lut_read, // 当前读取 Softmax 指数查找表
  input wire i_pool_read, // 当前读取池化输入数据
  input wire [31:0] i_load_base, // 普通读取的完整字节基址
  input wire [31:0] i_load_offset, // 普通读取相对基址的字节偏移
  input wire [31:0] i_lut_base, // Softmax 查找表的字节基址
  input wire [7:0] i_lut_index, // Softmax 查找表中四字节表项的索引
  input wire [31:0] i_pool_base, // 池化输入的完整字节基址
  input wire [31:0] i_pool_offset, // 池化输入相对基址的字节偏移
  input wire [15:0] i_pool_channel, // 池化输入当前通道的字节偏移
  output wire [31:0] o_base, // 本次读取选择的完整字节基址
  output wire [31:0] o_offset, // 本次读取选择的完整字节偏移
  output wire [15:0] o_channel // 本次读取选择的通道字节偏移
);
  //! 0. 末级读取来源选择
  //! --------------------


  logic [31:0] o_base_int;
  logic [15:0] o_channel_int;
  logic [31:0] o_offset_int;
  always_comb begin
    o_base_int = i_load_base;
    o_offset_int = i_load_offset;
    o_channel_int = 16'd0;
    if (i_lut_read) begin
      o_base_int = i_lut_base;
      o_offset_int = {22'd0, i_lut_index, 2'b00};
    end else if (i_pool_read) begin
      o_base_int = i_pool_base;
      o_offset_int = i_pool_offset;
      o_channel_int = i_pool_channel;
    end
  end

  assign o_base = o_base_int;
  assign o_channel = o_channel_int;
  assign o_offset = o_offset_int;
endmodule

// --- vector_interval_bound.sv ---
// 检查有符号坐标是否位于给定左闭右开区间 [i_minimum, i_maximum)。
module vector_interval_bound (
    input wire signed [16:0] i_coordinate, // 待检查的有符号坐标
    input wire signed [16:0] i_minimum, // 有效坐标区间的左端点，包含该端点
    input wire signed [16:0] i_maximum, // 有效坐标区间的右端点，不包含该端点
    output wire o_inside // 当前坐标处于给定的左闭右开区间
);
    assign o_inside = (i_coordinate >= i_minimum) && (i_coordinate < i_maximum);
endmodule

// --- vector_parameter_row_end.sv ---
// 判断当前 DMA 总线拍是否覆盖参数数组末尾，每个参数占四字节。
// 列索引、拍字节数和元素数保持完整三十二位运算语义，输出为当前周期组合资格。
module vector_parameter_row_end #(
    parameter int p_column_width = 6,
    parameter int p_active_width = 5,
    parameter int p_bus_bytes = 8
) (
    input wire [p_column_width-1:0] i_column_base, // 本拍返回数据的起始字节索引
    input wire [p_active_width-1:0] i_active, // 本行需要返回的四字节参数数量
    output wire o_complete // 当前完整总线拍覆盖本行末尾
);
    localparam int p_cmp_w = (p_column_width > (p_active_width + 2) ? p_column_width : (p_active_width + 2)) + 1;
    assign o_complete = (p_cmp_w'(i_column_base) + p_cmp_w'(p_bus_bytes)) >= (p_cmp_w'(i_active) << 2);
endmodule

// ============================================================================
// Consolidated from: rtl/npu/conv/vector/address/vector_engine_address.sv
// ============================================================================
// SPDX-License-Identifier: Apache-2.0
// 生成向量、窗口及 DMA 地址，并保存坐标边界与请求资格。
module vector_engine_address #(
  parameter int p_tile = 16,
  parameter bit p_registered_read_phase = 1'b0,
  parameter int p_bus_width = 32,
  parameter int p_dma_size = 4*p_tile,
  parameter int p_pe_count = (p_tile < 16) ? p_tile : 16,
  parameter int p_window_lanes = (p_pe_count >= 16) ? 16 : (p_bus_width / 8),
  parameter bit p_shared_storage_enable = 1'b0,
  parameter int p_shared_storage_addr_width = 12,
  parameter int p_max_taps = 49,
  parameter int p_pool_max_taps = 256,
  localparam int p_bus_bytes=p_bus_width/8,
  localparam int p_bus_shift=$clog2(p_bus_bytes),
  localparam int p_active_count_w = $clog2(p_tile + 1),
  localparam int p_tap_limit = p_max_taps > p_pool_max_taps ? p_max_taps : p_pool_max_taps,
  localparam int p_tap_count_w = $clog2(p_tap_limit + 1),
  localparam int p_tile_index_w = $clog2(p_tile + p_pe_count + 1),
  localparam int p_input_index_w = $clog2(p_dma_size),
  localparam bit p_input_bank_storage = p_tile==16 && p_pe_count==8 && p_dma_size==64 &&
      p_bus_width==64 && p_window_lanes==8,
  localparam int p_window_count_width = $clog2(p_window_lanes+1),
  localparam int p_window_count_leaves = 1 << $clog2(p_window_lanes)
) (
  input wire clk, // 模块工作时钟。
  input wire rst_n, // 低有效复位输入。
  input wire i_start, // 提交一个新的向量计算任务。
  input wire vector_engine_pkg::vector_engine_cfg_t i_cfg, // 当前待接收的向量任务配置。
  input wire i_dma_cfg_ready, // 共享 DMA 能够接收当前读取配置。
  output wire o_dma_conv_enable, // 共享 DMA 采用卷积窗口展开方式。
  output wire o_dma_range_enable, // 共享 DMA 启用已配置的读取区间检查。
  output wire conv_im2col_pkg::conv_cfg_t o_dma_conv_cfg, // 提供给共享 DMA 的卷积窗口配置。
  output wire [31:0] o_dma_range_base [4], // 共享 DMA 各读取区间的起始字节地址。
  output wire [32:0] o_dma_range_end [4], // 共享 DMA 各读取区间的右端地址，不包含该地址。
  output wire o_win_req_valid, // 卷积窗口读取请求有效。
  input wire i_win_req_ready, // 卷积前端能够接收当前窗口请求。
  output wire [31:0] o_win_req_p0, // 窗口请求对应的线性输出位置起点。
  output wire [31:0] o_win_req_q0, // 窗口请求对应的卷积归约位置起点。
  output wire [p_active_count_w-1:0] o_win_req_cols, // 当前窗口请求需要返回的通道数。
  output wire [1:0] o_win_req_tag, // 当前窗口请求分配的输入缓存槽标签。
  input wire i_win_rsp_valid, // 卷积前端返回的窗口数据有效。
  output wire o_win_rsp_ready, // 能够接收卷积前端的窗口数据。
  input wire [1:0] i_win_rsp_tag, // 返回窗口数据所属的输入缓存槽标签。
  input wire [p_window_lanes-1:0] i_win_rsp_mask, // 本拍返回窗口数据的有效通道掩码。
  input wire i_win_rsp_last, // 当前返回数据结束本次窗口请求。
  input wire i_win_rsp_error, // 卷积前端报告当前窗口读取错误。
  input wire i_win_busy, // 卷积窗口前端仍有正在处理的请求。
  input wire i_weight_read_valid, // 共享权重存储返回数据有效。
  input wire i_ps_read_valid, // 共享部分和存储返回数据有效。
  input wire i_rd_req, // 向共享 DMA 仲裁器申请读取资源。
  output wire o_rd_start, // 启动已获得授权的 DMA 读取任务。
  input wire i_rd_granted, // 共享 DMA 仲裁器授予读取资源。
  output wire [31:0] o_rd_base_addr, // DMA 读取的起始字节地址。
  output wire [31:0] o_rd_row_stride, // DMA 相邻读取行的字节间隔。
  output wire [31:0] o_rd_rows_to_read, // 当前 DMA 任务需要读取的行数。
  output wire [31:0] o_rd_valid_cols, // 当前 DMA 读取行的有效列数。
  output wire [7:0] o_rd_burst_len_m1, // DMA 每行读取的突发拍数减一。
  output wire o_rd_use_16bits, // DMA 返回数据采用十六位元素。
  input wire i_rd_busy, // 共享 DMA 正在执行读取。
  input wire i_rd_done, // 共享 DMA 的当前读取任务完成。
  input wire i_rd_valid [p_bus_width/8], // DMA 返回数据各通道的有效标志。
  input wire [$clog2(p_dma_size)-1:0] i_rd_col_base, // DMA 本拍返回数据的起始列索引。
  input wire [p_bus_width-1:0] i_rd_raw_data, // DMA 返回的原始总线数据。
  input wire i_rd_raw_valid, // DMA 原始总线返回数据有效。
  input wire i_wr_busy, // 共享 DMA 仍在执行写入。
  input wire i_read_done_q, // 已保存的 DMA 读取完成状态。
  input wire vector_engine_control_pkg::state_t i_state, // 向量控制器当前的状态编码。
  input wire i_state_soft_lut_read, // 控制器正在读取 Softmax 指数近似表。
  input wire i_state_pool_read, // 控制器正在读取池化输入数据。
  input wire i_state_failed, // 控制器正在处理任务错误。
  input wire i_state_compute_commit, // 控制器正在提交本轮计算结果。
  input wire i_state_dw_execute, // 控制器正在发射深度卷积计算。
  input wire i_state_output_init, // 控制器正在初始化当前输出分块。
  input wire i_state_dw_finish, // 控制器正在完成当前深度卷积输出位置。
  input wire i_window_fetch_phase, // 当前状态允许继续预取输入窗口。
  input wire vector_engine_control_pkg::load_t i_load_kind, // 当前 DMA 读取的数据类型。
  input wire [5:0] i_load_read_select, // 各类读取来源的独立选择标志。
  input wire vector_engine_pkg::vector_engine_cfg_t i_c, // 当前已保存的向量任务配置。
  input wire i_spatial, // 当前任务为深度卷积或空间池化运算。
  input wire i_depthwise, // 当前任务执行八位深度卷积。
  input wire i_vector_hadamard, // 当前向量任务执行逐元素乘法。
  input wire i_add_s8, // 当前任务执行量化八位向量加法。
  input wire i_binary_vector, // 当前任务需要两路向量输入。
  input wire i_softmax_s8, // 当前任务执行八位 Softmax。
  output wire [31:0] o_channels, // 当前空间任务的通道总数。
  input wire [31:0] i_position, // 当前处理的线性输出空间位置。
  input wire [15:0] i_channel_base, // 当前通道分块的首通道编号。
  input wire [p_active_count_w-1:0] i_active, // 当前分块实际使用的通道或元素数量。
  input wire [p_tap_count_w-1:0] i_taps, // 当前卷积核或池化窗口的总位置数。
  input wire [15:0] i_ox, // 当前计算输出位置的横坐标。
  output wire [15:0] o_fetch_ox_next, // 窗口预取扫描的下一输出横坐标。
  input wire [p_tap_count_w-1:0] i_kx, // 当前卷积核位置的横坐标。
  input wire [p_tap_count_w-1:0] i_kernel_last_column, // 当前卷积核的最后一个列坐标。
  input wire [p_tap_count_w-1:0] i_tap, // 当前计算使用的卷积核线性位置。
  input wire [p_tap_count_w-1:0] i_valid_taps, // 当前输出位置已累计的有效窗口位置数。
  input wire [31:0] i_vector_offset, // 当前向量分块相对输入起点的元素偏移。
  output wire [31:0] o_channel_remaining, // 当前通道起点之后尚需处理的通道数。
  output wire [15:0] o_channel_next, // 完成当前分块后的下一首通道编号。
  output wire o_channel_has_more, // 当前分块之后仍有空间通道需要处理。
  output wire [p_active_count_w-1:0] o_vector_next_active, // 下一向量分块需要处理的有效元素数。
  output wire o_vector_has_more, // 当前分块之后仍有向量元素需要处理。
  input wire [p_tile_index_w-1:0] i_compute_index, // 当前并行计算组的首元素索引。
  output wire o_compute_group_last_q, // 已保存的当前并行计算组为末组的条件。
  output wire o_pool_pixel_has_more_q, // 已保存的池化批次还有后续像素的条件。
  input wire [31:0] i_fetch_tap_offset, // 预取卷积核位置相对窗口起点的通道偏移。
  input wire [31:0] i_position_offset, // 当前输出空间位置的线性字节偏移。
  input wire [31:0] i_pool_byte_offset, // 当前池化批次相对输入基址的字节偏移。
  output wire [31:0] o_fetch_position_next, // 窗口预取扫描的下一线性输出位置。
  output wire [31:0] o_fetch_tap_offset_next, // 下一预取卷积核位置的通道偏移。
  output wire [31:0] o_position_offset_next, // 下一输出空间位置的线性字节偏移。
  output wire [31:0] o_pool_byte_offset_next, // 下一池化输入批次的字节偏移。
  output wire [31:0] o_vector_offset_next, // 下一向量分块相对输入起点的元素偏移。
  output wire o_parameter_row_last_fire, // 本拍参数返回数据结束当前参数数组行。
  output wire o_parameter_three_rows, // 偏置、乘数和移位数组能够用三行连续描述符读取。
  output wire o_parameter_two_rows, // 乘数和移位数组能够用两行连续描述符读取。
  input wire i_shared_weight_write_pending, // 共享权重存储仍有等待完成的写入。
  input wire i_tap_last_modulo, // 随卷积核位置保存的末项标志。
  input wire signed [17:0] i_input_y, // 当前计算对应的有符号输入纵坐标。
  input wire signed [17:0] i_input_x, // 当前计算对应的有符号输入横坐标。
  input wire signed [17:0] i_input_origin_x, // 当前输出窗口起点的有符号输入横坐标。
  input wire signed [17:0] i_input_origin_y, // 当前输出窗口起点的有符号输入纵坐标。
  output wire o_param_bad, // 运行地址或参数检查发现错误。
  output wire o_dw_in_bounds, // 当前深度卷积采样坐标处于输入图像范围。
  output wire [15:0] o_output_last_column, // 输出图像的最后一个列坐标。
  input wire [32:0] i_checked_range_end [4], // 配置检查完成的四个读取区间右端地址。
  output wire o_global_pool, // 当前池化窗口覆盖整个输入图像。
  input wire [63:0] i_position_count, // 配置检查得到的输出空间位置总数。
  input wire i_config_check_done, // 当前向量配置检查完成。
  input wire i_dw_issue_fire, // 本周期接受一组深度卷积乘加输入。
  input wire i_dw_group_last, // 当前深度卷积输入为本次通道分块的末组。
  input wire i_dw_tap_advance, // 深度卷积计算推进到下一卷积核位置。
  input wire i_dw_snapshot_fire, // 保存一个输出位置的完整深度卷积累加结果。
  input wire i_dw_fold_fire, // 深度卷积末核位折叠推进脉冲。
  input wire [1:0] i_dw_shared_inflight, // 共享量化器中仍在处理的深度卷积请求数量。
  input wire i_writeback_busy, // 结果写回仍有待处理数据或事务。
  output wire o_avg_power_two, // 当前平均池化的除数为二的整数次幂。
  output wire [5:0] o_avg_shift, // 二的整数次幂平均池化所需的右移位数。
  input wire i_input_range_mode, // DMA 当前配置采用输入张量读取区间。
  input wire [1:0] i_read_bank, // 当前计算读取的输入缓存槽号。
  input wire [1:0] i_wf_bank, // 窗口预取分配的输入缓存槽号。
  output wire [1:0] o_input_bank_mask, // 输入缓存槽号循环推进时使用的低位掩码。
  output wire [3:0] o_input_ready, // 四个输入缓存槽的数据就绪标志。
  output wire [3:0] o_input_reserved, // 四个输入缓存槽的请求预留标志。
  output wire o_input_drain_ready, // 输入读取、共享存储及结果写回均已排空。
  output wire [p_input_index_w-1:0] o_input_read_base, // 当前计算读取槽的输入存储起始元素索引。
  output wire [p_input_index_w-1:0] o_input_response_base, // 当前返回槽的输入存储起始元素索引。
  input wire [4:0] i_window_received, // 当前窗口已接收的有效元素数。
  output wire [4:0] o_window_count_o_sum, // 计入本拍有效通道后的窗口接收元素总数。
  output wire o_window_response_fire, // 本周期接收卷积窗口返回数据。
  output wire o_window_request_fire, // 本周期提交卷积窗口请求。
  output wire o_window_fetch_advance, // 预取窗口已提交或越过无效坐标，可以推进扫描。
  output wire o_window_response_fault, // 窗口返回的错误标志或元素数量检查失败。
  input wire i_window_write_pending, // 已接收窗口数据尚待写入输入存储。
  input wire [31:0] i_fetch_position, // 窗口预取当前的线性输出位置。
  input wire i_fetch_position_valid, // 已保存的预取输出位置范围条件。
  input wire [15:0] i_fetch_ox, // 窗口预取当前的输出横坐标。
  input wire signed [17:0] i_fetch_x, // 窗口预取当前的有符号输入横坐标。
  input wire signed [17:0] i_fetch_y, // 窗口预取当前的有符号输入纵坐标。
  input wire signed [17:0] i_fetch_origin_x, // 预取输出窗口起点的有符号输入横坐标。
  input wire signed [17:0] i_fetch_origin_y, // 预取输出窗口起点的有符号输入纵坐标。
  output wire [17:0] o_coordinate_step_o_value [8], // 八个并行坐标步进候选的计算结果。
  output wire o_next_window_valid_q, // 已保存的下一采样窗口坐标有效条件。
  output wire signed [17:0] o_next_window_x, // 下一采样窗口的有符号输入横坐标。
  output wire signed [17:0] o_next_window_y, // 下一采样窗口的有符号输入纵坐标。
  output wire o_kernel_column_end, // 当前卷积核横坐标已到达末列。
  output wire [15:0] o_padding_x_negative, // 横向填充尺寸取负后保留的低十六位。
  output wire [15:0] o_padding_y_negative, // 纵向填充尺寸取负后保留的低十六位。
  input wire [7:0] i_soft_lut_index_q, // 已保存的 Softmax 指数表读取索引。
  input wire [p_tap_count_w-1:0] i_pool_taps_remaining, // 尚需读取的池化窗口位置数量。
  input wire [p_input_index_w:0] i_pool_pixels, // 当前池化输入批次覆盖的像素数量。
  input wire [p_input_index_w:0] i_pool_received, // 当前池化输入批次已接收的有效元素数。
  input wire [p_input_index_w:0] i_pool_pixel, // 当前正在归约的池化批次内像素索引。
  input wire [p_input_index_w:0] i_pool_elements, // 当前池化输入批次需要接收的元素总数。
  output wire [p_input_index_w:0] o_pool_next_elements, // 下一池化输入批次需要接收的元素总数。
  output wire [p_input_index_w:0] o_pool_next_pixels, // 下一池化输入批次覆盖的像素数量。
  input wire [p_input_index_w:0] i_pool_row_remaining, // 当前池化读取行尚需返回的字节数。
  output wire [p_bus_shift:0] o_pool_beat_count, // 当前池化返回拍包含的有效元素数。
  output wire o_pool_read_complete_saved, // DMA 完成时保存的池化输入数量完整条件。
  output wire [31:0] o_position_next, // 当前线性输出位置加一后的结果。
  output wire [31:0] o_write_origin_next, // 下一写回阶段需要采用的输出字节地址。
  input wire i_zo_ema,
  input wire i_zo_upd,
  input wire [1:0] i_fetch_step_sel
);
  logic start;
  vector_engine_pkg::vector_engine_cfg_t cfg;
  logic dma_cfg_ready;
  logic dma_conv_enable;
  logic dma_range_enable;
  conv_im2col_pkg::conv_cfg_t dma_conv_cfg;
  logic [31:0] dma_range_base [4];
  logic [32:0] dma_range_end [4];
  logic win_req_valid;
  logic win_req_ready;
  logic [31:0] win_req_p0;
  logic [31:0] win_req_q0;
  logic [p_active_count_w-1:0] win_req_cols;
  logic [1:0] win_req_tag;
  logic win_rsp_valid;
  logic win_rsp_ready;
  logic [1:0] win_rsp_tag;
  logic [p_window_lanes-1:0] win_rsp_mask;
  logic win_rsp_last;
  logic win_rsp_error;
  logic win_busy;
  logic rd_req;
  logic rd_start;
  logic rd_granted;
  logic [31:0] rd_base_addr;
  logic [31:0] rd_row_stride;
  logic [31:0] rd_rows_to_read;
  logic [31:0] rd_valid_cols;
  logic [7:0] rd_burst_len_m1;
  logic rd_use_16bits;
  logic rd_busy;
  logic rd_done;
  logic rd_valid [p_bus_width/8];
  logic [$clog2(p_dma_size)-1:0] rd_col_base;
  logic [p_bus_width-1:0] rd_raw_data;
  logic rd_raw_valid;
  logic wr_busy;
  logic read_done_q;
  vector_engine_control_pkg::state_t state;
  logic state_failed;
  logic state_compute_commit;
  logic state_dw_execute;
  logic state_output_init;
  logic state_dw_finish;
  logic window_fetch_phase;
  vector_engine_control_pkg::load_t load_kind;
  vector_engine_pkg::vector_engine_cfg_t c;
  logic spatial;
  logic depthwise;
  logic binary_vector;
  logic softmax_s8;
  logic [31:0] channels;
  logic [31:0] position;
  logic [15:0] channel_base;
  logic [p_active_count_w-1:0] active;
  logic [p_tap_count_w-1:0] taps;
  logic [15:0] ox;
  logic [15:0] fetch_ox_next;
  logic [p_tap_count_w-1:0] kx;
  logic [p_tap_count_w-1:0] kernel_last_column;
  logic [p_tap_count_w-1:0] tap;
  logic [p_tap_count_w-1:0] valid_taps;
  logic [31:0] vector_offset;
  logic [31:0] channel_remaining;
  logic signed [16:0] channel_remaining_q;
  logic [15:0] channel_next;
  logic channel_has_more;
  logic [p_active_count_w-1:0] vector_next_active;
  logic vector_has_more;
  logic [p_tile_index_w-1:0] compute_index;
  logic compute_group_last_q;
  logic pool_pixel_has_more_q;
  logic [31:0] fetch_tap_offset;
  logic [31:0] position_offset;
  logic [31:0] pool_byte_offset;
  logic [31:0] fetch_position_next;
  logic [31:0] fetch_tap_offset_next;
  logic [31:0] position_offset_next;
  logic [31:0] pool_byte_offset_next;
  logic [31:0] vector_offset_next;
  logic parameter_row_last_fire;
  logic parameter_row_complete;
  logic parameter_three_rows;
  logic parameter_two_rows;
  logic shared_weight_write_pending;
  logic tap_last_modulo;
  logic signed [17:0] input_y;
  logic signed [17:0] input_x;
  logic signed [17:0] input_origin_x;
  logic signed [17:0] input_origin_y;
  logic param_bad;
  logic dw_in_bounds;
  logic [15:0] output_last_column;
  logic [32:0] checked_range_end [4];
  logic global_pool;
  logic [63:0] position_count;
  logic config_check_done;
  logic dw_issue_fire;
  logic dw_group_last;
  logic dw_tap_advance;
  logic dw_snapshot_fire;
  logic [1:0] dw_shared_inflight;
  logic writeback_busy;
  logic avg_power_two;
  logic [5:0] avg_shift;
  logic input_range_mode;
  logic [1:0] read_bank;
  logic [1:0] wf_bank;
  logic [1:0] input_bank_mask;
  logic [3:0] input_ready;
  logic [3:0] input_reserved;
  logic input_drain_ready;
  logic [p_input_index_w-1:0] input_read_base;
  logic [p_input_index_w-1:0] input_response_base;
  logic [4:0] window_received;
  logic [4:0] window_count_o_sum;
  logic window_response_fire;
  logic window_request_fire;
  logic window_fetch_advance;
  logic window_response_fault;
  logic window_write_pending;
  logic [31:0] fetch_position;
  logic fetch_position_valid;
  logic [15:0] fetch_ox;
  logic signed [17:0] fetch_x;
  logic signed [17:0] fetch_y;
  logic signed [17:0] fetch_origin_x;
  logic signed [17:0] fetch_origin_y;
  logic [17:0] coordinate_step_o_value [8];
  logic next_window_valid_q;
  logic signed [17:0] next_window_x;
  logic signed [17:0] next_window_y;
  logic kernel_column_end;
  logic [15:0] padding_x_negative;
  logic [15:0] padding_y_negative;
  logic [7:0] soft_lut_index_q;
  logic [p_tap_count_w-1:0] pool_taps_remaining;
  logic [p_input_index_w:0] pool_pixels;
  logic [p_input_index_w:0] pool_received;
  logic [p_input_index_w:0] pool_pixel;
  logic [p_input_index_w:0] pool_elements;
  logic [p_input_index_w:0] pool_next_elements;
  logic [p_input_index_w:0] pool_next_pixels;
  logic [p_input_index_w:0] pool_row_remaining;
  logic [p_bus_shift:0] pool_beat_count;
  logic pool_read_complete_saved;
  logic [31:0] position_next;
  logic [31:0] write_origin_next;

  // 端口与内部保存值之间使用显式连续连接。
  assign start = i_start;
  assign cfg = i_cfg;
  assign dma_cfg_ready = i_dma_cfg_ready;
  assign o_dma_conv_enable = dma_conv_enable;
  assign o_dma_range_enable = dma_range_enable;
  assign o_dma_conv_cfg = dma_conv_cfg;
  assign o_dma_range_base = dma_range_base;
  assign o_dma_range_end = dma_range_end;
  assign o_win_req_valid = win_req_valid;
  assign win_req_ready = i_win_req_ready;
  assign o_win_req_p0 = win_req_p0;
  assign o_win_req_q0 = win_req_q0;
  assign o_win_req_cols = win_req_cols;
  assign o_win_req_tag = win_req_tag;
  assign win_rsp_valid = i_win_rsp_valid;
  assign o_win_rsp_ready = win_rsp_ready;
  assign win_rsp_tag = i_win_rsp_tag;
  assign win_rsp_mask = i_win_rsp_mask;
  assign win_rsp_last = i_win_rsp_last;
  assign win_rsp_error = i_win_rsp_error;
  assign win_busy = i_win_busy;
  assign rd_req = i_rd_req;
  assign o_rd_start = rd_start;
  assign rd_granted = i_rd_granted;
  assign o_rd_base_addr = rd_base_addr;
  assign o_rd_row_stride = rd_row_stride;
  assign o_rd_rows_to_read = rd_rows_to_read;
  assign o_rd_valid_cols = rd_valid_cols;
  assign o_rd_burst_len_m1 = rd_burst_len_m1;
  assign o_rd_use_16bits = rd_use_16bits;
  assign rd_busy = i_rd_busy;
  assign rd_done = i_rd_done;
  assign rd_valid = i_rd_valid;
  assign rd_col_base = i_rd_col_base;
  assign rd_raw_data = i_rd_raw_data;
  assign rd_raw_valid = i_rd_raw_valid;
  assign wr_busy = i_wr_busy;
  assign read_done_q = i_read_done_q;
  assign state = i_state;
  assign state_failed = i_state_failed;
  assign state_compute_commit = i_state_compute_commit;
  assign state_dw_execute = i_state_dw_execute;
  assign state_output_init = i_state_output_init;
  assign state_dw_finish = i_state_dw_finish;
  assign window_fetch_phase = i_window_fetch_phase;
  assign load_kind = i_load_kind;
  assign c = i_c;
  assign spatial = i_spatial;
  assign depthwise = i_depthwise;
  assign binary_vector = i_binary_vector;
  assign softmax_s8 = i_softmax_s8;
  assign o_channels = channels;
  assign position = i_position;
  assign channel_base = i_channel_base;
  assign active = i_active;
  assign taps = i_taps;
  assign ox = i_ox;
  assign o_fetch_ox_next = fetch_ox_next;
  assign kx = i_kx;
  assign kernel_last_column = i_kernel_last_column;
  assign tap = i_tap;
  assign valid_taps = i_valid_taps;
  assign vector_offset = i_vector_offset;
  assign o_channel_remaining = channel_remaining;
  assign o_channel_next = channel_next;
  assign o_channel_has_more = channel_has_more;
  assign o_vector_next_active = vector_next_active;
  assign o_vector_has_more = vector_has_more;
  assign compute_index = i_compute_index;
  assign o_compute_group_last_q = compute_group_last_q;
  assign o_pool_pixel_has_more_q = pool_pixel_has_more_q;
  assign fetch_tap_offset = i_fetch_tap_offset;
  assign position_offset = i_position_offset;
  assign pool_byte_offset = i_pool_byte_offset;
  assign o_fetch_position_next = fetch_position_next;
  assign o_fetch_tap_offset_next = fetch_tap_offset_next;
  assign o_position_offset_next = position_offset_next;
  assign o_pool_byte_offset_next = pool_byte_offset_next;
  assign o_vector_offset_next = vector_offset_next;
  assign o_parameter_row_last_fire = parameter_row_last_fire;
  assign o_parameter_three_rows = parameter_three_rows;
  assign o_parameter_two_rows = parameter_two_rows;
  assign shared_weight_write_pending = i_shared_weight_write_pending;
  assign tap_last_modulo = i_tap_last_modulo;
  assign input_y = i_input_y;
  assign input_x = i_input_x;
  assign input_origin_x = i_input_origin_x;
  assign input_origin_y = i_input_origin_y;
  assign o_param_bad = param_bad;
  assign o_dw_in_bounds = dw_in_bounds;
  assign o_output_last_column = output_last_column;
  assign checked_range_end = i_checked_range_end;
  assign o_global_pool = global_pool;
  assign position_count = i_position_count;
  assign config_check_done = i_config_check_done;
  assign dw_issue_fire = i_dw_issue_fire;
  assign dw_group_last = i_dw_group_last;
  assign dw_tap_advance = i_dw_tap_advance;
  assign dw_snapshot_fire = i_dw_snapshot_fire;
  assign dw_shared_inflight = i_dw_shared_inflight;
  assign writeback_busy = i_writeback_busy;
  assign o_avg_power_two = 1'b0;
  assign o_avg_shift = 6'd0;
  assign input_range_mode = i_input_range_mode;
  assign read_bank = i_read_bank;
  assign wf_bank = i_wf_bank;
  assign o_input_bank_mask = input_bank_mask;
  assign o_input_ready = input_ready;
  assign o_input_reserved = input_reserved;
  assign o_input_drain_ready = input_drain_ready;
  assign o_input_read_base = input_read_base;
  assign o_input_response_base = input_response_base;
  assign window_received = i_window_received;
  assign o_window_count_o_sum = window_count_o_sum;
  assign o_window_response_fire = window_response_fire;
  assign o_window_request_fire = window_request_fire;
  assign o_window_fetch_advance = window_fetch_advance;
  assign o_window_response_fault = window_response_fault;
  assign window_write_pending = i_window_write_pending;
  assign fetch_position = i_fetch_position;
  assign fetch_position_valid = i_fetch_position_valid;
  assign fetch_ox = i_fetch_ox;
  assign fetch_x = i_fetch_x;
  assign fetch_y = i_fetch_y;
  assign fetch_origin_x = i_fetch_origin_x;
  assign fetch_origin_y = i_fetch_origin_y;
  assign o_coordinate_step_o_value = coordinate_step_o_value;
  assign o_next_window_valid_q = next_window_valid_q;
  assign o_next_window_x = next_window_x;
  assign o_next_window_y = next_window_y;
  assign o_kernel_column_end = kernel_column_end;
  assign o_padding_x_negative = padding_x_negative;
  assign o_padding_y_negative = padding_y_negative;
  assign soft_lut_index_q = i_soft_lut_index_q;
  assign pool_taps_remaining = i_pool_taps_remaining;
  assign pool_pixels = i_pool_pixels;
  assign pool_received = i_pool_received;
  assign pool_pixel = i_pool_pixel;
  assign pool_elements = i_pool_elements;
  assign o_pool_next_elements = pool_next_elements;
  assign o_pool_next_pixels = pool_next_pixels;
  assign pool_row_remaining = i_pool_row_remaining;
  assign o_pool_beat_count = pool_beat_count;
  assign o_pool_read_complete_saved = pool_read_complete_saved;
  assign o_position_next = position_next;
  assign o_write_origin_next = write_origin_next;


  logic [16:0] channel_next_value;
  logic [p_active_count_w:0] vector_low_sum;
  logic vector_high_equal;
  logic vector_high_less;
  logic vector_high_next_equal;
  logic vector_high_next_less;
  logic [p_active_count_w:0] vector_remaining_low;
  logic [p_active_count_w-1:0] vector_next_active_comb;
  logic [31-p_active_count_w:0] vector_high_increment;
  logic [31-p_active_count_w:0] vector_remaining_carry_needed;
  logic [31-p_active_count_w:0] vector_remaining_carry_generated;
  logic [31-p_active_count_w:0] vector_remaining_carry_expected;
  logic vector_remaining_high_zero;
  logic unused_vector_remaining_carry;
  logic vector_has_more_comb;
  logic [31:0] window_request_offset;
  logic [31:0] parameter_row_stride;
  logic input_row_in_bounds;
  logic origin_column_in_bounds;
  logic origin_row_in_bounds;
  logic next_origin_column_valid;
  logic next_origin_row_valid;
  logic signed [16:0] dilation_x_min;
  logic signed [16:0] dilation_x_max;
  logic signed [16:0] dilation_y_min;
  logic signed [16:0] dilation_y_max;
  logic signed [16:0] stride_x_min;
  logic signed [16:0] stride_x_max;
  logic signed [16:0] stride_y_min;
  logic signed [16:0] stride_y_max;
  logic [31:0] load_bytes;
  logic avg_power_two_next;
  logic [5:0] avg_shift_next;
  logic cache_power_two;
  logic [5:0] cache_channel_shift;
  logic cache_power_two_next;
  logic [5:0] cache_channel_shift_next;
  logic input_slot_release;
  logic input_ready_clear_all;
  logic input_ready_release;
  logic input_drain_local_idle;
  logic window_slot_available;
  logic window_request_idle;
  logic window_request_release_enabled;
  logic window_position_valid;
  logic input_reservations_clear;
  logic [$clog2(p_window_lanes+1)-1:0] window_response_count;
  logic [4:0] window_count_i_value;
  logic [4:0] window_count_i_increment;
  logic [4:0] window_count_i_target;
  logic window_count_i_carry;
  logic window_count_o_equal;
  logic unused_window_count_carry;
  logic [p_window_count_width-1:0] window_count_tree [2*p_window_count_leaves];
  logic window_fetch_enabled;
  logic window_fetch_in_bounds;
  logic window_response_last_q;
  logic window_response_error_q;
  logic window_response_count_ok_q;
  logic [1:0] window_response_tag;
  logic input_response_pending;
  logic [17:0] coordinate_step_i_value [8];
  logic [15:0] coordinate_step_i_delta [8];
  logic next_window_valid;
  logic signed [17:0] next_column_x;
  logic signed [17:0] next_row_y;
  logic input_x_fits_interval;
  logic input_y_fits_interval;
  logic origin_x_fits_interval;
  logic origin_y_fits_interval;
  logic next_column_valid;
  logic next_row_valid;
  logic [3:0] coordinate_interval_valid;
  logic signed [16:0] interval_coordinate [4];
  logic signed [16:0] interval_minimum [4];
  logic signed [16:0] interval_maximum [4];
  logic [15:0] dilation_x_negative;
  logic signed [16:0] dilation_x_maximum;
  logic [15:0] dilation_y_negative;
  logic signed [16:0] dilation_y_maximum;
  logic [15:0] stride_x_negative;
  logic signed [16:0] stride_x_maximum;
  logic [15:0] stride_y_negative;
  logic signed [16:0] stride_y_maximum;
  logic [15:0] output_last_column_next;
  logic [p_input_index_w:0] pool_capacity;
  logic [p_input_index_w:0] pool_count_i_a;
  logic [p_input_index_w:0] pool_count_i_b;
  logic [p_input_index_w:0] pool_count_i_target;
  logic pool_count_i_carry;
  logic pool_count_o_equal;
  logic pool_received_equal;
  logic pool_receive_complete;
  logic unused_position_carry;
  logic [31:0] read_address_base;
  logic [31:0] read_address_offset;
  logic [15:0] read_address_channel;
  logic [31:0] read_select_i_load_base;
  logic [31:0] read_select_i_load_offset;
  logic read_select_i_lut_read;
  logic read_select_i_pool_read;
  logic [1:0] unused_read_address_carry;
  logic [31:0] parameter_stride_i_b;
  logic parameter_stride_carry;
  logic parameter_stride_equal;
  logic parameter_bases_equal;
  logic [31:0] parameter_row_stride_next;
  logic parameter_two_rows_next;
  logic parameter_three_rows_next;
  logic parameter_bias_before_multiplier;
  logic unused_parameter_bias_equal;
  logic [31:0] write_address_offset;
  logic [31:0] write_main_offset;
  logic [16:0] write_channel_offset;
  logic [1:0] unused_write_origin_carry;
  logic [31:0] write_origin_fast;

  assign fetch_ox_next = fetch_ox + 16'd1;
  // 宽计数和地址偏移按互斥工作模式复用 32 位加法器。
  assign fetch_position_next = fetch_position + 32'd1;
  wire [31:0] shared_tap_pool_offset_next = (global_pool ? pool_byte_offset : fetch_tap_offset) + channels;
  assign fetch_tap_offset_next = shared_tap_pool_offset_next;
  assign pool_byte_offset_next = shared_tap_pool_offset_next;
  assign position_offset_next = position_offset + channels;
  wire [31:0] shared_vec_win_offset_next =
      (spatial ? fetch_tap_offset : vector_offset) +
      (spatial ? {16'd0, channel_base} : 32'(active));
  assign vector_offset_next = shared_vec_win_offset_next;
  assign window_request_offset = shared_vec_win_offset_next;

  assign kernel_column_end = (kx == kernel_last_column);
  // 8 路坐标步进按互斥分组复用为 3 路 19 位饱和加法器：
  // 0: 卷积核列/行步进 (kernel_column_end 互斥)
  // 1: 输出窗口原点列/行步进 (ox == output_last_column 互斥)
  // 2: 预取扫描四路步进 (i_fetch_step_sel 互斥)
  logic [17:0] shared_step_val [3];
  logic [15:0] shared_step_delta [3];
  logic [17:0] shared_step_out [3];
  wire ox_at_last_col = (ox == output_last_column);
  assign shared_step_val[0] = kernel_column_end ? $unsigned(input_y) : $unsigned(input_x);
  assign shared_step_delta[0] = kernel_column_end ? c.image.dilation_h : c.image.dilation_w;
  assign shared_step_val[1] = ox_at_last_col ? $unsigned(input_origin_y) : $unsigned(input_origin_x);
  assign shared_step_delta[1] = ox_at_last_col ? c.image.stride_h : c.image.stride_w;
  wire _unused_fetch_step_sel = &{1'b0, i_fetch_step_sel};
  assign shared_step_val[2]   = $unsigned(fetch_x);
  assign shared_step_delta[2] = c.image.dilation_w;
  logic [17:0] fetch_step_val [4];
  logic [15:0] fetch_step_delta [4];
  logic [17:0] fetch_step_out [4];
  assign fetch_step_val[0]   = $unsigned(fetch_x);        assign fetch_step_delta[0] = c.image.dilation_w;
  assign fetch_step_val[1]   = $unsigned(fetch_y);        assign fetch_step_delta[1] = c.image.dilation_h;
  assign fetch_step_val[2]   = $unsigned(fetch_origin_x); assign fetch_step_delta[2] = c.image.stride_w;
  assign fetch_step_val[3]   = $unsigned(fetch_origin_y); assign fetch_step_delta[3] = c.image.stride_h;
  for (genvar coordinate = 0; coordinate < 2; coordinate++) begin : g_coordinate_step
    logic signed [18:0] coordinate_extended, increment_extended;
    logic signed [18:0] coordinate_sum;
    logic signed [17:0] coordinate_next;
    assign coordinate_extended = $signed({shared_step_val[coordinate][17], shared_step_val[coordinate]});
    assign increment_extended = $signed({3'b000, shared_step_delta[coordinate]});
    assign coordinate_sum = coordinate_extended + increment_extended;
    assign coordinate_next = !coordinate_sum[18] && (|coordinate_sum[17:16]) ?
        18'sd65536 : coordinate_sum[17:0];
    assign shared_step_out[coordinate] = coordinate_next;
  end
  assign shared_step_out[2] = fetch_step_out[0];
  for (genvar fc = 0; fc < 4; fc++) begin : g_fetch_step
    logic signed [18:0] fc_ext, fc_inc, fc_sum;
    assign fc_ext = $signed({fetch_step_val[fc][17], fetch_step_val[fc]});
    assign fc_inc = $signed({3'b000, fetch_step_delta[fc]});
    assign fc_sum = fc_ext + fc_inc;
    assign fetch_step_out[fc] = !fc_sum[18] && (|fc_sum[17:16]) ? 18'sd65536 : fc_sum[17:0];
  end
  assign coordinate_step_o_value[0] = shared_step_out[0];
  assign coordinate_step_o_value[1] = shared_step_out[0];
  assign coordinate_step_o_value[2] = shared_step_out[1];
  assign coordinate_step_o_value[3] = shared_step_out[1];
  assign coordinate_step_o_value[4] = fetch_step_out[0];
  assign coordinate_step_o_value[5] = fetch_step_out[1];
  assign coordinate_step_o_value[6] = fetch_step_out[2];
  assign coordinate_step_o_value[7] = fetch_step_out[3];
  // 完成条件逐位检查所需进位，保留接收计数的三十二位回绕行为。
  assign window_count_i_value = window_received;
  assign window_count_i_increment = 5'(window_response_count);
  assign window_count_i_target = 5'(active);
  assign window_count_i_carry = 1'b0;
  assign window_count_o_sum = window_count_i_value + window_count_i_increment;
  assign window_count_o_equal = (window_count_o_sum == window_count_i_target);
  assign unused_window_count_carry = 1'b0;
  assign next_column_x = $signed(shared_step_out[0]);
  assign next_row_y = $signed(shared_step_out[0]);

  // 配置阶段保存坐标增量对应的有效区间。运行时并行比较当前坐标与两个端点，
  // 十七位符号扩展检查覆盖完整三十四位坐标，范围判断不再依赖坐标加法的进位。
  assign input_x_fits_interval = (input_x[17] == input_x[16]);
  assign input_y_fits_interval = (input_y[17] == input_y[16]);
  assign origin_x_fits_interval = (input_origin_x[17] == input_origin_x[16]);
  assign origin_y_fits_interval = (input_origin_y[17] == input_origin_y[16]);
  assign interval_coordinate[0]=input_x[16:0];
  assign interval_coordinate[1]=input_y[16:0];
  assign interval_coordinate[2]=input_origin_x[16:0];
  assign interval_coordinate[3]=input_origin_y[16:0];
  assign interval_minimum[0]=dilation_x_min;
  assign interval_minimum[1]=dilation_y_min;
  assign interval_minimum[2]=stride_x_min;
  assign interval_minimum[3]=stride_y_min;
  assign interval_maximum[0]=dilation_x_max;
  assign interval_maximum[1]=dilation_y_max;
  assign interval_maximum[2]=stride_x_max;
  assign interval_maximum[3]=stride_y_max;
  for (genvar interval=0;interval<4;interval++) begin : g_coordinate_interval
    vector_interval_bound u_bound (
        .i_coordinate(interval_coordinate[interval]),
        .i_minimum(interval_minimum[interval]), .i_maximum(interval_maximum[interval]),
        .o_inside(coordinate_interval_valid[interval])
    );
  end
  assign next_column_valid = input_x_fits_interval && coordinate_interval_valid[0] && input_row_in_bounds;
  assign next_row_valid = origin_column_in_bounds && input_y_fits_interval && coordinate_interval_valid[1];
  assign next_origin_column_valid = origin_x_fits_interval && coordinate_interval_valid[2] && origin_row_in_bounds;
  assign next_origin_row_valid = (c.image.pad_left == 16'd0) && (c.image.input_w != 16'd0) &&
      origin_y_fits_interval && coordinate_interval_valid[3];

  // 空间任务 CHECK_WAIT 持续 >200 拍，复用单个 17 位减法器在 11 拍内串行计算全部配置区间与负填充。
  logic [3:0] cfg_sub_step;
  logic [15:0] cfg_sub_lhs_nz, cfg_sub_rhs_lo, cfg_sub_rhs_hi;
  logic [16:0] cfg_sub_lhs, cfg_sub_rhs, cfg_sub_diff;
  always_comb begin
    cfg_sub_lhs_nz = cfg_sub_step[3] ? c.image.output_w :
                     cfg_sub_step[1] ? c.image.input_h : c.image.input_w;
    cfg_sub_lhs = cfg_sub_step[0] ? {1'b0, cfg_sub_lhs_nz} : 17'd0;
    case (cfg_sub_step[2:1])
      2'd0: cfg_sub_rhs_lo = c.image.dilation_w;
      2'd1: cfg_sub_rhs_lo = c.image.dilation_h;
      2'd2: cfg_sub_rhs_lo = c.image.stride_w;
      default: cfg_sub_rhs_lo = c.image.stride_h;
    endcase
    cfg_sub_rhs_hi = cfg_sub_step[0] ? 16'd1 :
                     cfg_sub_step[1] ? c.image.pad_top : c.image.pad_left;
    cfg_sub_rhs = {1'b0, cfg_sub_step[3] ? cfg_sub_rhs_hi : cfg_sub_rhs_lo};
    cfg_sub_diff = cfg_sub_lhs - cfg_sub_rhs;
  end

  always_ff @(posedge clk) begin
    if (state == vector_engine_control_pkg::CHECK) begin
      cfg_sub_step <= 4'd0;
    end else if (state == vector_engine_control_pkg::CHECK_WAIT && cfg_sub_step < 4'd11) begin
      case (cfg_sub_step)
        4'd0:  dilation_x_min <= $signed({(|c.image.dilation_w), cfg_sub_diff[15:0]});
        4'd1:  dilation_x_max <= $signed(cfg_sub_diff);
        4'd2:  dilation_y_min <= $signed({(|c.image.dilation_h), cfg_sub_diff[15:0]});
        4'd3:  dilation_y_max <= $signed(cfg_sub_diff);
        4'd4:  stride_x_min <= $signed({(|c.image.stride_w), cfg_sub_diff[15:0]});
        4'd5:  stride_x_max <= $signed(cfg_sub_diff);
        4'd6:  stride_y_min <= $signed({(|c.image.stride_h), cfg_sub_diff[15:0]});
        4'd7:  stride_y_max <= $signed(cfg_sub_diff);
        4'd8:  padding_x_negative <= cfg_sub_diff[15:0];
        4'd9:  output_last_column <= cfg_sub_diff[15:0];
        default: padding_y_negative <= cfg_sub_diff[15:0];
      endcase
      cfg_sub_step <= cfg_sub_step + 4'd1;
    end
  end
  // 单拍数量由已保存的行长度决定，完成条件在响应到达前并行计算。
  assign pool_beat_count = 32'(pool_row_remaining)>p_bus_bytes ? (p_bus_shift+1)'(p_bus_bytes) :
      (p_bus_shift+1)'(pool_row_remaining);
  assign pool_count_i_a = pool_received;
  assign pool_count_i_b = (p_input_index_w+1)'(pool_beat_count);
  assign pool_count_i_target = pool_elements;
  assign pool_count_i_carry = 1'b0;
  assign pool_received_equal = pool_received == pool_elements;
  assign pool_receive_complete = rd_valid[0] ? pool_count_o_equal : pool_received_equal;
  always_ff @(posedge clk) begin
    if (rd_done) pool_read_complete_saved <= pool_receive_complete;
  end
  assign pool_count_o_equal = (pool_count_i_a + pool_count_i_b) == pool_count_i_target;

  // 像素位置的递增结果供完成判断和状态更新共同使用。
  assign position_next = position + 32'd1;
  assign unused_position_carry = 1'b0;

  // 跨互斥阶段复用单套 33 位减法器：CHECK 计算参数行步长，CHECK_WAIT 首拍计算偏置步长，
  // 向量运行阶段计算剩余元素数 vector_remaining_ext（零额外周期开销）。
  wire shared_sub_param_row  = (state == vector_engine_control_pkg::CHECK);
  wire shared_sub_param_bias = (state == vector_engine_control_pkg::CHECK_WAIT) && (cfg_sub_step == 4'd0);
  wire [31:0] shared_sub_lhs = shared_sub_param_row  ? c.shift_base :
                               shared_sub_param_bias ? c.multiplier_base : c.length;
  wire [31:0] shared_sub_rhs = shared_sub_param_row  ? c.multiplier_base :
                               shared_sub_param_bias ? c.bias_base : vector_offset_next;
  wire [32:0] shared_sub_ext = {1'b0, shared_sub_lhs} - {1'b0, shared_sub_rhs};
  wire [32:0] vector_remaining_ext = shared_sub_ext;
  assign vector_has_more_comb = !vector_remaining_ext[32] && (vector_remaining_ext[31:0] != 32'd0);
  assign vector_next_active_comb = (vector_remaining_ext[31:0] < 32'(p_tile)) ?
      p_active_count_w'(vector_remaining_ext[31:0]) : p_active_count_w'(p_tile);
  // 一个分块的偏移和有效通道数在计算期间保持稳定，转移周期使用准备好的条件。
  always_ff @(posedge clk) begin
    vector_has_more <= vector_has_more_comb;
    vector_next_active <= vector_next_active_comb;
  end
  assign channels = {16'd0,c.image.input_c};
  // CONFIGURE 或 DRAIN_TILE 保存完整差值，TILE_INIT 再形成通道数与掩码。
  always_ff @(posedge clk) begin
    channel_remaining_q <= $signed({1'b0, c.image.input_c}) - $signed({1'b0, channel_base});
  end
  assign channel_remaining = 32'(channel_remaining_q);
  assign channel_next_value = {1'b0,channel_base} + 17'(active);
  always_ff @(posedge clk) begin
    channel_next <= channel_next_value[15:0];
    channel_has_more <= channel_next_value < 17'(channels);
  end
  vector_coordinate_bound #(.p_coord_width(18)) u_input_row_bound (
      .i_coordinate(input_y), .i_limit(c.image.input_h), .o_in_bounds(input_row_in_bounds)
  );
  vector_coordinate_bound #(.p_coord_width(18)) u_origin_column_bound (
      .i_coordinate(input_origin_x), .i_limit(c.image.input_w), .o_in_bounds(origin_column_in_bounds)
  );
  vector_coordinate_bound #(.p_coord_width(18)) u_origin_row_bound (
      .i_coordinate(input_origin_y), .i_limit(c.image.input_h), .o_in_bounds(origin_row_in_bounds)
  );
  // DW 发射读取与坐标同时保存的有效位；权重地址选择只经过寄存后的范围结果。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      dw_in_bounds <= 1'b0;
    end else if (state_output_init) begin
      dw_in_bounds <= origin_column_in_bounds && origin_row_in_bounds;
    end else if (state_dw_execute && dw_tap_advance && !tap_last_modulo) begin
      dw_in_bounds <= kernel_column_end ? next_row_valid : next_column_valid;
    end else if ((state_dw_finish && dw_snapshot_fire) || i_dw_fold_fire) begin
      dw_in_bounds <= (ox == output_last_column) ? next_origin_row_valid : next_origin_column_valid;
    end else if (state == vector_engine_control_pkg::TAP_NEXT) begin
      dw_in_bounds <= next_window_valid;
    end else if (state_compute_commit && compute_group_last_q && spatial && !global_pool) begin
      dw_in_bounds <= next_window_valid_q;
    end
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) global_pool <= 1'b0;
    else if (state==vector_engine_control_pkg::IDLE && start)
      global_pool <= cfg.op <= vector_engine_pkg::MINPOOL_S8 && cfg.op != vector_engine_pkg::DW_S8 &&
                     cfg.image.output_h==1 && cfg.image.output_w==1 &&
                     cfg.image.kernel_h==cfg.image.input_h && cfg.image.kernel_w==cfg.image.input_w &&
                     cfg.image.pad_top==0 && cfg.image.pad_left==0 &&
                     cfg.image.dilation_h==1 && cfg.image.dilation_w==1;
  end
  // 十六路计算配置保存四个完整通道组；较窄配置保存两个完整组或四个半组。
  // 槽位预留允许 DMA 提前发出请求，并按顺序接收响应。
  assign window_fetch_enabled=spatial && !global_pool && window_fetch_phase;
  vector_window_bounds #(.p_coord_width(18)) u_window_bounds (
      .i_x(fetch_x), .i_y(fetch_y), .i_width(c.image.input_w), .i_height(c.image.input_h),
      .o_in_bounds(window_fetch_in_bounds)
  );
  assign input_bank_mask=p_pe_count>=16 || active<=p_active_count_w'(p_tile/2) ? 2'b11 : 2'b01;
  assign input_read_base=active<=p_active_count_w'(p_tile/2) ?
      (p_input_index_w'(read_bank)<<($clog2(p_tile)-1)) : (p_input_index_w'(read_bank)<<$clog2(p_tile));
  assign input_response_base=active<=p_active_count_w'(p_tile/2) ?
      (p_input_index_w'(win_rsp_tag)<<($clog2(p_tile)-1)) : (p_input_index_w'(win_rsp_tag)<<$clog2(p_tile));
  // 预取位置资格与位置同步保存；仿真中对未知输入保持四态比较行为。
  assign window_position_valid = fetch_position_valid;
  assign window_slot_available = window_fetch_enabled &&
      window_position_valid && window_fetch_in_bounds;
  // 就绪标志保存当前窗口，预留标志保存下一窗口，两者分别记录数据和请求。
  // 深度卷积可在当前窗口消费前预约后续窗口，其余操作等待槽位释放。
  assign input_slot_release = dw_issue_fire && dw_group_last && (wf_bank == read_bank);
  // 槽位范围、预留和故障资格先并行完成，权重返回触发的发射只参与末级选择。
  wire dw_pipe_mode = depthwise || (spatial && !global_pool && !c.vector_s16);
  assign window_request_idle = window_slot_available && !window_response_fault &&
      !input_reserved[wf_bank] && (dw_pipe_mode || !input_ready[wf_bank]);
  assign window_request_release_enabled = window_slot_available && dw_pipe_mode && !window_response_fault &&
      !input_reserved[wf_bank] && dw_group_last && (wf_bank == read_bank);
  vector_window_request_qualify u_window_request_qualify (
      .i_idle(window_request_idle), .i_release_enabled(window_request_release_enabled),
      .i_release(dw_issue_fire), .o_valid(win_req_valid)
  );
  assign win_req_p0=fetch_position;
  assign win_req_q0=window_request_offset;
  assign win_req_cols=active;
  assign win_req_tag=wf_bank;
  // 末组操作数捕获后，就绪标志在边沿清空，随后才接收对应槽位的后续数据。
  // 错误响应和失败状态持续接收待完成请求，使任务能够排空窗口队列。
  assign win_rsp_ready = !dw_pipe_mode || !input_ready[win_rsp_tag] ||
      state_failed || win_rsp_error;
  assign window_request_fire=win_req_valid && win_req_ready;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      window_response_last_q <= 1'b0;
      window_response_error_q <= 1'b0;
      window_response_count_ok_q <= 1'b0;
    end else begin
      window_response_last_q <= window_response_fire && win_rsp_last;
      if (window_response_fire) begin
        window_response_error_q <= win_rsp_error;
        window_response_count_ok_q <= window_count_o_equal;
      end
    end
  end
  // 响应标签由有效位保护，复位期间保持数据，接收边沿保存同拍标签。
  always_ff @(posedge clk) begin
    if (!rst_n) begin
    end else if (window_response_fire) window_response_tag <= win_rsp_tag;
  end
  assign window_response_fault = window_response_last_q &&
      (window_response_error_q || !window_response_count_ok_q);
  assign window_response_fire=win_rsp_valid && win_rsp_ready;
  assign window_fetch_advance=window_request_fire ||
    (window_fetch_enabled && window_position_valid && !window_fetch_in_bounds);
  assign input_reservations_clear = (state == vector_engine_control_pkg::CHECK) || (state == vector_engine_control_pkg::TILE_INIT) ||
      (state_failed && input_drain_ready);
  assign input_response_pending = p_input_bank_storage &&
      (window_response_last_q || window_write_pending);
  // 本地活动并行归并，共享存储返回的有效资格只参与最后一级排空判断。
  assign input_drain_local_idle = !rd_busy && !read_done_q && !wr_busy && !win_busy &&
      !input_response_pending && !writeback_busy && !shared_weight_write_pending &&
      dw_shared_inflight == 0 && dma_cfg_ready;
  assign input_drain_ready = input_drain_local_idle &&
      (!p_shared_storage_enable || (!i_weight_read_valid && !i_ps_read_valid));
  assign input_ready_clear_all = (state == vector_engine_control_pkg::CHECK) || (state == vector_engine_control_pkg::TILE_INIT) ||
      (state_failed && input_drain_ready);
  assign input_ready_release = (dw_issue_fire && dw_group_last) ||
      (state_compute_commit && compute_group_last_q && !global_pool && spatial);

  // 各槽分别保存就绪状态，完成返回与计算释放并行译码，清空条件具有最高优先级。
  for (genvar bank = 0; bank < 4; bank++) begin : g_input_ready
    logic response_selected, clear_selected;
    assign response_selected = p_input_bank_storage ?
        window_response_last_q && window_response_tag == 2'(bank) :
        window_response_fire && win_rsp_last && win_rsp_tag == 2'(bank);
    assign clear_selected = input_ready_clear_all || (input_ready_release && read_bank == 2'(bank));
    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) input_ready[bank] <= 1'b0;
      else input_ready[bank] <= !clear_selected &&
          (response_selected ? !(p_input_bank_storage ? window_response_error_q : win_rsp_error) : input_ready[bank]);
    end
  end

  // 每个槽位并行生成接收和释放条件，就绪信号只参与最后的数据选择。
  // 同周期返回完成优先释放对应槽位，初始化和错误恢复同时清空全部槽位。
  for (genvar bank = 0; bank < 4; bank++) begin : g_input_reservation
    logic request_selected, release_selected;
    assign request_selected = window_slot_available && (wf_bank == 2'(bank)) &&
        ((p_pe_count < 16 && dw_pipe_mode) || (dw_pipe_mode && !window_response_fault) ||
         !input_ready[bank] || input_slot_release);
    assign release_selected = input_reservations_clear ||
        (p_input_bank_storage ? window_response_last_q && window_response_tag == 2'(bank) :
         window_response_fire && win_rsp_last && win_rsp_tag == 2'(bank));
    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) input_reserved[bank] <= 1'b0;
      else input_reserved[bank] <= !release_selected &&
          (input_reserved[bank] || (win_req_ready && request_selected));
    end
  end
  // 相邻通道成对求和，逐层统计有效元素数量。
  assign window_count_tree[0] = '0;
  for (genvar lane = 0; lane < p_window_count_leaves; lane++) begin : g_window_count_leaf
    if (lane < p_window_lanes) begin : g_present
      assign window_count_tree[p_window_count_leaves+lane] = p_window_count_width'(win_rsp_mask[lane]);
    end else begin : g_empty
      assign window_count_tree[p_window_count_leaves+lane] = '0;
    end
  end
  for (genvar node = 1; node < p_window_count_leaves; node++) begin : g_window_count_sum
    assign window_count_tree[node] = window_count_tree[2*node] + window_count_tree[2*node+1];
  end
  assign window_response_count = window_count_tree[1];
  always_comb begin
    cache_power_two_next=1'b1;
    case (32'(active))
      32'd1: cache_channel_shift_next=0;
      32'd2: cache_channel_shift_next=1;
      32'd4: cache_channel_shift_next=2;
      32'd8: cache_channel_shift_next=3;
      32'd16: cache_channel_shift_next=4;
      32'd32: cache_channel_shift_next=5;
      32'd64: cache_channel_shift_next=6;
      default: begin cache_channel_shift_next=0;cache_power_two_next=1'b0;end
    endcase
    pool_next_pixels=pool_capacity;
    if (32'(pool_next_pixels)>32'(pool_taps_remaining)) pool_next_pixels=(p_input_index_w+1)'(pool_taps_remaining);
    pool_next_elements=cache_power_two ? pool_next_pixels<<cache_channel_shift : (p_input_index_w+1)'(active);
    next_window_x=kernel_column_end ? input_origin_x : next_column_x;
    next_window_y=kernel_column_end ? next_row_y : input_y;
    // 两组候选坐标先分别检查范围，再选择下一个卷积核位置。
    next_window_valid=spatial && !global_pool && tap+1<taps &&
      (kernel_column_end ? next_row_valid : next_column_valid);
    avg_power_two_next=1'b0;
    avg_shift_next=6'd0;
  end

  // 通道数在分块初始化时保存，池化请求准备前完成容量和移位量译码。
  always_ff @(posedge clk) begin
    cache_power_two <= cache_power_two_next;
    cache_channel_shift <= cache_channel_shift_next;
    // 16 PE 配置使用四组完整输入缓存（4*p_tile），同步放大全局池化单次突发像素容量以减少 DMA 停顿。
    pool_capacity <= cache_power_two_next && active >= 4 ?
        (p_input_index_w+1)'(p_pe_count >= 16 ? 4*p_tile : 2*p_tile) >> cache_channel_shift_next :
        (p_input_index_w+1)'(1);
    // avg_power_two/avg_shift 已统一由共享池化除法器处理。
  end

  // 执行阶段提前保存下一坐标的范围判断，提交阶段直接选择后续状态。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) next_window_valid_q <= 1'b0;
    else if (state == vector_engine_control_pkg::EXECUTE) next_window_valid_q <= next_window_valid;
  end

  // 执行周期保存通道组末项判断，提交周期直接使用该条件。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      compute_group_last_q <= 1'b0;
      pool_pixel_has_more_q <= 1'b0;
    end else if (state == vector_engine_control_pkg::EXECUTE) begin
      compute_group_last_q <= ((p_tile_index_w+1)'(compute_index) + (p_tile_index_w+1)'(p_pe_count)) >= (p_tile_index_w+1)'(active);
      pool_pixel_has_more_q <= pool_pixel + 1 < pool_pixels;
    end
  end

  // 四个末地址已在检查阶段按当前配置分配槽位。
  for (genvar range_index = 0; range_index < 4; range_index++) begin : g_dma_range_end
    assign dma_range_end[range_index] = checked_range_end[range_index];
  end
  always_comb begin
    // 配置等待期间持续提供描述符，接收边沿由就绪信号决定。
    dma_conv_enable = spatial;
    dma_range_enable = 1'b1;
    dma_conv_cfg = c.image;
    dma_conv_cfg.input_base = c.input_base;
    dma_conv_cfg.group_c = c.image.input_c;
    dma_conv_cfg.group_offset = 0;
    dma_conv_cfg.input_s16 = c.vector_s16;
    dma_conv_cfg.windowed = spatial;
    dma_conv_cfg.prefetch_enable = 1;
    for (int i=0;i<4;i++) begin dma_range_base[i]=0; end
    if (global_pool && input_range_mode) begin
      dma_range_base[0]=c.input_base;
    end else if (depthwise) begin
      dma_range_base[0]=c.rhs_base;
      if (c.bias_base!=0) begin
        dma_range_base[1]=c.bias_base;
      end
      dma_range_base[2]=c.multiplier_base;
      dma_range_base[3]=c.shift_base;
    end else if (!spatial) begin
      dma_range_base[0]=c.input_base;
      if (binary_vector || softmax_s8) begin
        dma_range_base[1]=c.rhs_base;
      end
    end
  end

  assign rd_start = rd_req && rd_granted;

  // 等距参数数组由二维 DMA 连续读取，接收端在每行结束后切换参数类型。
  // CHECK 拍复用 shared_sub_ext 锁存行步长，CHECK_WAIT 首拍锁存偏置等距标志。
  assign parameter_row_stride_next = shared_sub_ext[31:0];
  assign parameter_two_rows_next = !shared_sub_ext[32] && (shared_sub_ext[31:0] != 32'd0);
  assign parameter_stride_equal = !shared_sub_ext[32] && (shared_sub_ext[31:0] == parameter_row_stride);
  assign parameter_three_rows_next = (c.bias_base != 32'd0) &&
      !(depthwise && c.vector_s16) &&
      parameter_two_rows && parameter_stride_equal;
  // 配置检查期间保存参数行描述符，随后各通道复用相同的步长与行数判断。
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      parameter_row_stride <= '0;
      parameter_two_rows <= 1'b0;
      parameter_three_rows <= 1'b0;
    end else if (state == vector_engine_control_pkg::CHECK) begin
      parameter_row_stride <= parameter_row_stride_next;
      parameter_two_rows <= parameter_two_rows_next;
      parameter_three_rows <= 1'b0;
    end else if (state == vector_engine_control_pkg::CHECK_WAIT && cfg_sub_step == 4'd0) begin
      parameter_three_rows <= parameter_three_rows_next;
    end
  end
  // 返回列与本行元素数在独立组合模块中形成末拍资格，控制器直接选择该结果。
  vector_parameter_row_end #(
    .p_column_width(p_input_index_w), .p_active_width(p_active_count_w), .p_bus_bytes(p_bus_bytes)
  ) u_parameter_row_end (
    .i_column_base(rd_col_base), .i_active(active), .o_complete(parameter_row_complete)
  );
  assign parameter_row_last_fire = state==vector_engine_control_pkg::LOAD_WAIT && rd_raw_valid &&
      (load_kind==vector_engine_control_pkg::LD_BIAS || load_kind==vector_engine_control_pkg::LD_MULT || load_kind==vector_engine_control_pkg::LD_SHIFT) &&
      parameter_row_complete;

  // 低八位突发编码仅需低 (8 + p_bus_shift) 位运算，消除多余高位进位链。
  function automatic logic [7:0] burst_length_from_bytes(input logic [31:0] value);
    localparam int p_bw = 8 + p_bus_shift;
    logic [p_bw-1:0] v_lo;
    v_lo = value[p_bw-1:0];
    burst_length_from_bytes = 8'(((v_lo + p_bw'(p_bus_bytes - 1)) >> p_bus_shift) - 8'd1);
  endfunction

  // 预寄存静态移位选择，避免 LCV-QZO 模式叠加到 load_read_select -> DMA 基址关键路径。
  logic ld_a_shift1_q, ld_b_shift1_q;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ld_a_shift1_q <= 1'b0;
      ld_b_shift1_q <= 1'b0;
    end else begin
      ld_a_shift1_q <= c.vector_s16 || i_zo_ema || i_zo_upd;
      ld_b_shift1_q <= c.vector_s16 && !i_zo_upd;
    end
  end

  // 普通读取先准备完整地址分量，专用模式在独立末级选择。
  always_comb begin
    read_select_i_load_base = 32'd0;
    read_select_i_load_offset = 32'd0;
      read_select_i_load_base =
          ({32{i_load_read_select[0] | i_load_read_select[5]}} & c.rhs_base) |
          ({32{i_load_read_select[1]}} & c.bias_base) |
          ({32{i_load_read_select[2]}} & c.multiplier_base) |
          ({32{i_load_read_select[3]}} & c.shift_base) |
          ({32{i_load_read_select[4]}} & c.input_base);
      read_select_i_load_offset =
          ({32{i_load_read_select[0]}} & {16'd0, channel_base}) |
          ({32{i_load_read_select[1]}} & ((depthwise && c.vector_s16) ? {13'd0, channel_base, 3'b000} : {14'd0, channel_base, 2'b00})) |
          ({32{|i_load_read_select[3:2]}} & {14'd0, channel_base, 2'b00}) |
          ({32{i_load_read_select[4]}} & (ld_a_shift1_q ? {vector_offset[30:0], 1'b0} : vector_offset)) |
          ({32{i_load_read_select[5]}} & (ld_b_shift1_q ? {vector_offset[30:0], 1'b0} : vector_offset));
    
  end
  assign read_select_i_lut_read = i_state_soft_lut_read;
  assign read_select_i_pool_read = i_state_pool_read;
  vector_read_address_select u_read_select (
    .i_lut_read(read_select_i_lut_read), .i_pool_read(read_select_i_pool_read),
    .i_load_base(read_select_i_load_base), .i_load_offset(read_select_i_load_offset),
    .i_lut_base(c.rhs_base), .i_lut_index(soft_lut_index_q),
    .i_pool_base(c.input_base), .i_pool_offset(pool_byte_offset), .i_pool_channel(channel_base),
    .o_base(read_address_base), .o_offset(read_address_offset), .o_channel(read_address_channel)
  );
  vector_read_address_add u_read_address (
    .clk(clk), .i_base(read_address_base), .i_offset(read_address_offset),
    .i_channel({1'b0, read_address_channel}), .o_address(rd_base_addr),
    .o_carry(unused_read_address_carry)
  );
  always_comb begin
    logic [31:0] burst_bytes_sel;
    rd_row_stride = 0;
    rd_rows_to_read = 1;
    rd_valid_cols = 32'(active);
    rd_use_16bits = !spatial && ((load_kind == vector_engine_control_pkg::LD_A) ? (c.vector_s16 || i_zo_ema || i_zo_upd) : (c.vector_s16 && !i_zo_upd));
    load_bytes = 32'(active) << rd_use_16bits;
    case (load_kind)
      vector_engine_control_pkg::LD_WEIGHT: begin
        rd_use_16bits = 1'b0;
        rd_rows_to_read = 32'(taps);
        rd_row_stride = channels;
        load_bytes = 32'(active);
      end
      vector_engine_control_pkg::LD_BIAS, vector_engine_control_pkg::LD_MULT, vector_engine_control_pkg::LD_SHIFT: begin
        rd_use_16bits = 1'b0;
        if (depthwise && c.vector_s16 && load_kind==vector_engine_control_pkg::LD_BIAS) begin
          load_bytes = 32'(active) << 3;
          rd_valid_cols = 32'(active) << 3;
        end else begin
          load_bytes = 32'(active) << 2;
          rd_valid_cols = 32'(active) << 2;
        end
        if (load_kind==vector_engine_control_pkg::LD_BIAS && parameter_three_rows) begin
          rd_rows_to_read = 3;
          rd_row_stride = parameter_row_stride;
        end else if (load_kind==vector_engine_control_pkg::LD_MULT && parameter_two_rows) begin
          rd_rows_to_read = 2;
          rd_row_stride = parameter_row_stride;
        end
      end
      default: begin
      end
    endcase
    burst_bytes_sel = load_bytes;
    if (read_select_i_lut_read) begin
      rd_use_16bits = 1'b0;
      rd_valid_cols = 32'd4;
    end
    if (read_select_i_pool_read) begin
      rd_use_16bits = 1'b0;
      if (channels == 32'(active)) begin
        rd_rows_to_read = 32'd1;
        rd_valid_cols = 32'(pool_elements);
        rd_row_stride = 32'd0;
        burst_bytes_sel = 32'(pool_elements);
      end else begin
        rd_rows_to_read = 32'(pool_pixels);
        rd_valid_cols = 32'(active);
        rd_row_stride = channels;
        burst_bytes_sel = 32'(active);
      end
    end
    rd_burst_len_m1 = (read_select_i_lut_read && !read_select_i_pool_read) ? 8'd0 : burst_length_from_bytes(burst_bytes_sel);
    param_bad = 1'b0;
    for(int word=0;word<p_bus_width/32;word++) begin
      logic [31:0] pw;
      logic lt_m31, gt_7, gt_30;
      pw = rd_raw_data[word*32+:32];
      lt_m31 = pw[31] && !((&pw[30:5]) && (|pw[4:0]));
      gt_7   = !pw[31] && (|pw[30:3]);
      gt_30  = !pw[31] && ((|pw[30:5]) || (&pw[4:0]));
      if(state==vector_engine_control_pkg::LOAD_WAIT && rd_raw_valid &&
         ((rd_col_base>>2) + p_input_index_w'(word)) < p_input_index_w'(active))
        if (depthwise && c.vector_s16)
          param_bad |= (load_kind==vector_engine_control_pkg::LD_SHIFT) && (lt_m31 || gt_7);
        else
          param_bad |= ((load_kind==vector_engine_control_pkg::LD_SHIFT) && (lt_m31 || gt_30)) ||
                       ((load_kind==vector_engine_control_pkg::LD_MULT) && pw[31]);
    end
  end

  // 任务模式选择完整偏移，公共三输入加法器直接处理 S16 左移后的通道偏移，省去额外 32 位加法器。
  always_comb begin
    write_main_offset = 32'd0;
    write_channel_offset = 17'd0;
    if (spatial) begin
      if (c.vector_s16) begin
        write_main_offset = {position_offset[30:0], 1'b0};
        write_channel_offset = {channel_base, 1'b0};
      end else begin
        write_main_offset = position_offset;
        write_channel_offset = {1'b0, channel_base};
      end
    end else if (i_zo_ema || (i_add_s8 && c.vector_s16)) begin
      write_main_offset = {vector_offset[30:0], 1'b0};
    end else if (i_vector_hadamard) begin
      write_main_offset = {vector_offset[29:0], 2'b00};
    end else if (i_add_s8 || i_zo_upd || softmax_s8) begin
      write_main_offset = vector_offset;
    end
  end
  vector_read_address_add u_write_origin (
      .clk(clk), .i_base(c.output_base), .i_offset(write_main_offset),
      .i_channel(write_channel_offset), .o_address(write_origin_fast),
      .o_carry(unused_write_origin_carry)
  );
  assign write_origin_next = write_origin_fast;
endmodule

`default_nettype wire
