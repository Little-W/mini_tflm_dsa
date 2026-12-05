# conv_im2col_runtime_registers 逐信号接口

位宽和数组维度保留 RTL 参数表达式；结构体和枚举类型的位宽用 `$bits` 表示。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 寄存器更新时钟。 |
| `rst_n` | 输入 | `1` | 低有效异步复位。 |
| `i_state` | 输入 | `$bits(conv_im2col_frontend_pkg::st_t)` | 当前前端运行状态。 |
| `i_descriptor_check` | 输入 | `1` | 当前周期保存已提交描述符的首字和填充结果。 |
| `i_initial_group` | 输入 | `[1:0] [32:0]` | 配置准备阶段计算的连续分组和跨组位置。 |
| `i_stream_update` | 输入 | `[3:0]` | 行与卷积核位置推进时，分别允许写入相应坐标和地址。 |
| `i_group_payload` | 输入 | `[1:0] [31:0]` | 当前卷积核位置和输出行需要保存的通道组地址。 |
| `i_next_row_coordinate` | 输入 | `[1:0] [p_coord_width-1:0]` | 下一输出行起点的输入列、行坐标。 |
| `i_decode_advance` | 输入 | `[1:0] [31:0]` | 除法解码的下一被除位置和下一余数。 |
| `i_fast_coordinate` | 输入 | `[1:0] [31:0]` | 历史快速解码得到的输出列、行坐标。 |
| `i_wrap_pixel_sum` | 输入 | `[1:0] [32:0]` | 输出行和卷积核换行需要保存的像素位移。 |
| `i_active_after_chunk` | 输入 | `1` | 当前传输之后仍有有效输出列。 |
| `i_addr` | 输入 | `[31:0]` | 当前请求的字节地址。 |
| `i_address_position_valid` | 输入 | `1` | 当前坐标和累加位置位于有效输入范围。 |
| `i_cache_hint_pending` | 输入 | `1` | 缓存仍在等待预测提示。 |
| `i_cache_rsp_data` | 输入 | `[p_read_width-1:0]` | 缓存返回的当前数据字。 |
| `i_cfg` | 输入 | `$bits(conv_im2col_pkg::conv_cfg_t)` | 待接收的卷积配置。 |
| `i_cfg_input_bytes` | 输入 | `[63:0]` | 计算得到的输入张量字节数。 |
| `i_cfg_ok` | 输入 | `1` | 配置检查通过。 |
| `i_cfg_positions` | 输入 | `[31:0]` | 计算得到的输出位置总数。 |
| `i_cfg_prepare_phase` | 输入 | `[2:0]` | 配置计算和检查阶段。 |
| `i_cfg_ready` | 输入 | `1` | 新卷积配置可被接收。 |
| `i_cfg_red` | 输入 | `[31:0]` | 计算得到的累加长度。 |
| `i_cfg_sched_groups` | 输入 | `[31:0]` | 待保存的调度通道组数。 |
| `i_cfg_valid` | 输入 | `1` | 新卷积配置有效。 |
| `i_channel_addr` | 输入 | `[31:0]` | 当前输入位置的完整通道字节地址。 |
| `i_chunk_count` | 输入 | `[p_chunk_width-1:0]` | 当前输出传输包含的列数。 |
| `i_chunk_reaches_end` | 输入 | `1` | 当前传输到达输出行末。 |
| `i_committing_saved_word_hit` | 输入 | `1` | 已保存描述符命中准备阶段的数据字。 |
| `i_committing_tile` | 输入 | `[p_prepared_tile_width-1:0]` | 待接收分块的完整准备数据。 |
| `i_coordinate_low_difference` | 输入 | `[1:0] [16:0]` | 坐标低位减去填充值的结果和借位。 |
| `i_coordinate_payload` | 输入 | `[1:0] [p_coord_width-1:0]` | 当前操作需要保存的输入列、行坐标。 |
| `i_coordinate_product_sum` | 输入 | `[1:0] [32:0]` | 坐标乘积相加后的列、行结果。 |
| `i_current_q_div3` | 输入 | `[4:0]` | 当前累加位置除以三的商。 |
| `i_current_q_remainder` | 输入 | `[15:0]` | 当前累加位置除以三的余数。 |
| `i_decode_end_o_equal` | 输入 | `[2:0]` | 三种除法解码对应的行末比较结果。 |
| `i_descriptor_padding` | 输入 | `1` | 已保存描述符的填充判断。 |
| `i_descriptor_word_data` | 输入 | `[p_read_width-1:0]` | 描述符准备阶段保存的数据字。 |
| `i_finishing_tile` | 输入 | `1` | 当前周期完成分块输出。 |
| `i_group_address_sum` | 输入 | `[31:0]` | 通道乘积加输入起始地址的结果。 |
| `i_group_end_o_equal` | 输入 | `1` | 当前传输到达通道组末尾。 |
| `i_group_range_channel` | 输入 | `[5:0] [15:0]` | 各运行位置对应的组内通道索引。 |
| `i_group_shape_o_valid` | 输入 | `1` | 每组通道数可按位移计算商和余数。 |
| `i_group_width_shift` | 输入 | `[4:0]` | 每组通道数对应的二进制位移量。 |
| `i_history_limit_carry` | 输入 | `1` | 历史位置上界低位运算产生进位。 |
| `i_k_decode_value` | 输入 | `[5:0]` | 三列卷积核的行列解码结果。 |
| `i_kernel_column_payload` | 输入 | `[15:0]` | 当前操作需要保存的卷积核列。 |
| `i_kernel_decode_column` | 输入 | `[15:0]` | 按配置掩码得到的卷积核列。 |
| `i_kernel_shape_o_valid` | 输入 | `1` | 卷积核宽度可按位移计算商和余数。 |
| `i_kernel_width_shift` | 输入 | `[4:0]` | 卷积核宽度对应的二进制位移量。 |
| `i_next_q_current` | 输入 | `[32:0]` | 当前传输之后的累加位置。 |
| `i_next_row_addr` | 输入 | `[31:0]` | 下一输出行起点的字节地址。 |
| `i_next_row_idx` | 输入 | `[p_count_width-1:0]` | 下一输出行索引。 |
| `i_next_row_last` | 输入 | `1` | 下一输出行为分块最后一行。 |
| `i_next_row_padding` | 输入 | `1` | 下一输出行起点使用填充值。 |
| `i_next_row_pixel` | 输入 | `[31:0]` | 下一输出行起点的线性像素索引。 |
| `i_next_tap_padding` | 输入 | `1` | 下一卷积核位置使用填充值。 |
| `i_p_cache_select` | 输入 | `[1:0]` | 需要保存的输出位置历史项。 |
| `i_p_fast_valid` | 输入 | `1` | 历史位置快速解码结果有效。 |
| `i_pixel_payload` | 输入 | `[31:0]` | 当前操作需要保存的线性像素索引。 |
| `i_position_high_minus_one` | 输入 | `[p_row_high_width-1:0]` | 计算得到的输出位置上限高位减一值。 |
| `i_pred_busy` | 输入 | `1` | 后续使用预测器正在工作。 |
| `i_pred_done` | 输入 | `1` | 后续使用预测已经完成。 |
| `i_pred_rank` | 输入 | `[31:0]` | 预测得到的后续使用次序。 |
| `i_pred_start` | 输入 | `1` | 当前周期启动后续使用预测。 |
| `i_row_pair_dx_sum` | 输入 | `[32:0]` | 需要保存的相邻输出位置对列位移。 |
| `i_row_wrap` | 输入 | `1` | 输出位置沿列推进时换行。 |
| `i_shared_channel_product` | 输入 | `[1:0] [47:0]` | 共享乘法器返回的两项通道乘积。 |
| `i_shared_coordinate_product` | 输入 | `[3:0] [31:0]` | 共享乘法器返回的四项坐标乘积。 |
| `i_stream_operation_accept` | 输入 | `1` | 当前运行输出被接收。 |
| `i_stream_response_error` | 输入 | `1` | 当前缓存响应返回错误。 |
| `i_tap_wrap` | 输入 | `1` | 卷积核位置沿列推进时换行。 |
| `i_tile_commit` | 输入 | `1` | 当前周期接收分块描述符。 |
| `i_wr_ready` | 输入 | `1` | 当前输出数据可被接收。 |
| `i_wr_valid` | 输入 | `1` | 当前输出数据有效。 |
| `o_descriptor_index` | 输出 | `[2:0] [31:0]` | 分块起始输出位置、累加位置和卷积核位置。 |
| `o_group_advance` | 输出 | `[1:0] [32:0]` | 连续分组和跨行分组的下一个位置。 |
| `o_output_count` | 输出 | `[4:0] [p_count_width-1:0]` | 当前行列索引、分块行列数和有效列数。 |
| `o_output_coordinate` | 输出 | `[1:0] [15:0]` | 当前输出位置的列、行坐标。 |
| `o_kernel_coordinate` | 输出 | `[3:0] [15:0]` | 当前和初始卷积核位置的行、列坐标。 |
| `o_group_base` | 输出 | `[1:0] [31:0]` | 当前卷积核位置和输出行的通道组地址。 |
| `o_input_coordinate` | 输出 | `[1:0] [p_coord_width-1:0]` | 当前输入位置的列、行坐标。 |
| `o_history_coordinate` | 输出 | `[1:0] [15:0]` | 历史输出位置的列、行坐标。 |
| `o_wrap_dx` | 输出 | `[1:0] [32:0]` | 输出行和卷积核换行的有符号列位移。 |
| `o_axis_pixels` | 输出 | `[1:0] [32:0]` | 输出行和卷积核换行的像素跨度。 |
| `o_wrap_pixels` | 输出 | `[1:0] [32:0]` | 输出行和卷积核换行的有符号像素位移。 |
| `o_step_bytes` | 输出 | `[1:0] [31:0]` | 输出位置和卷积核位置沿列推进的字节数。 |
| `o_wrap_bytes` | 输出 | `[1:0] [31:0]` | 输出行和卷积核换行的字节位移。 |
| `o_row_coordinate` | 输出 | `[1:0] [p_coord_width-1:0]` | 当前输出行起点的输入列、行坐标。 |
| `o_coordinate_valid` | 输出 | `[2:0]` | 行地址、当前坐标地址和行坐标的有效位。 |
| `o_decode` | 输出 | `[2:0] [31:0]` | 除法解码的被除位置、商和余数。 |
| `o_address_product` | 输出 | `[1:0] [31:0]` | 地址生成保存的像素乘积和通道乘积。 |
| `o_address_step_phase` | 输出 | `[1:0]` | 地址步长准备阶段。 |
| `o_configuration` | 输出 | `$bits(conv_im2col_pkg::conv_cfg_t)` | 已保存的卷积配置。 |
| `o_initial_channel` | 输出 | `[15:0]` | 分块的初始通道索引。 |
| `o_configured` | 输出 | `1` | 配置已经通过检查。 |
| `o_coordinate_borrow` | 输出 | `[1:0]` | 坐标减去填充值时的列、行借位。 |
| `o_coordinate_product` | 输出 | `[3:0] [31:0]` | 坐标生成阶段保存的四个乘积。 |
| `o_coordinate_sum` | 输出 | `[1:0] [32:0]` | 坐标生成阶段保存的列、行加法结果。 |
| `o_fragment_image_fits` | 输出 | `1` | 输入片段能够保存在窗口缓存。 |
| `o_geometry_tile` | 输出 | `1` | 当前分块使用几何预测。 |
| `o_group_base_addr` | 输出 | `[31:0]` | 输入像素对应的通道组起始地址。 |
| `o_group_count` | 输出 | `[31:0]` | 已保存的调度通道组数。 |
| `o_history_position` | 输出 | `[31:0]` | 最近一次解码的输出位置。 |
| `o_history_overflow` | 输出 | `1` | 最近输出位置的上界计算产生进位。 |
| `o_history_position_valid` | 输出 | `1` | 最近输出位置历史项有效。 |
| `o_line_hint_rank` | 输出 | `[31:0]` | 最近一次预测得到的后续使用次序。 |
| `o_line_hint_valid` | 输出 | `1` | 最近一次预测返回的提示有效。 |
| `o_narrow_output` | 输出 | `1` | 当前分块使用窄通道输出。 |
| `o_history_valid` | 输出 | `[3:0]` | 四个输出位置历史项的有效位。 |
| `o_padding` | 输出 | `1` | 当前输出位置使用填充值。 |
| `o_past_active` | 输出 | `1` | 当前列已经越过有效输出范围。 |
| `o_pixel_index` | 输出 | `[31:0]` | 当前输入像素的线性索引。 |
| `o_position_count` | 输出 | `[31:0]` | 配置中的输出位置总数。 |
| `o_position_high_minus_one` | 输出 | `[p_row_high_width-1:0]` | 输出位置上限高位减一结果。 |
| `o_reduction_index` | 输出 | `[32:0]` | 当前累加位置及最高进位。 |
| `o_reduction_len` | 输出 | `[31:0]` | 配置中的累加长度。 |
| `o_row_base_addr` | 输出 | `[31:0]` | 当前输出行起点的字节地址。 |
| `o_row_base_pixel` | 输出 | `[31:0]` | 当前输出行起点的线性像素索引。 |
| `o_row_last` | 输出 | `1` | 当前输出行为分块最后一行。 |
| `o_row_pair_dx` | 输出 | `[32:0]` | 相邻输出位置对的有符号列位移。 |
| `o_slot` | 输出 | `[p_slot_width-1:0]` | 当前分块的目标存储槽。 |
| `o_tensor_bytes` | 输出 | `[31:0]` | 输入张量的字节数。 |
| `o_tile_done` | 输出 | `1` | 分块输出完成脉冲。 |
| `o_word_addr` | 输出 | `[31:0]` | 已保存缓存字的字节地址。 |
| `o_word_data` | 输出 | `[p_read_width-1:0]` | 已保存的缓存字。 |
| `o_word_valid` | 输出 | `1` | 已保存缓存字有效。 |
