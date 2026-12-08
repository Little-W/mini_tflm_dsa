# 向量地址与窗口

### `vector_engine_address`

![读取地址选择与加法实例连接](../figures/conv-vector/read-address-ports.png)

图源：[read-address-ports.drawio](../figures/conv-vector/read-address-ports.drawio)；[SVG](../figures/conv-vector/read-address-ports.svg)。三条连接依次对应 `read_address_base`、`read_address_offset` 和 `read_address_channel`；`rd_base_addr` 连接本模块输出 `o_rd_base_addr`。窗口坐标由 `u_window_bounds` 检查，请求资格由 `u_window_request_qualify` 形成。

其他直接实例包括窗口接收计数的 `u_window_count_equal` 和 `u_window_count_sum`，坐标区间比较的 `g_coordinate_interval[*].u_bound`，池化计数比较的 `u_pool_count_equal`，位置和向量长度处理的 `u_position_next`、`u_vector_length_compare`，以及三个坐标范围检查实例 `u_input_row_bound`、`u_origin_column_bound`、`u_origin_row_bound`。窗口位置比较使用 `u_window_position`；参数地址关系和行尾检查使用 `u_parameter_stride`、`u_parameter_stride_equal`、`u_parameter_bases_equal`、`u_parameter_bias_order` 和 `u_parameter_row_end`；输出地址计算使用 `u_write_origin` 与 `u_write_origin_four_state`。

其中，`u_window_count_equal`、`u_pool_count_equal` 和 `u_parameter_stride_equal` 使用 `add_equal`；`u_window_count_sum` 使用 `vector_window_count_add`；`g_coordinate_interval[*].u_bound` 使用 `vector_interval_bound`；三个坐标范围实例使用 `vector_coordinate_bound`。`u_position_next`、`u_parameter_stride` 和 `u_write_origin_four_state` 使用 `parallel_prefix_add`；`u_vector_length_compare` 使用 `unsigned_compare`；`u_window_position` 与 `u_parameter_bias_order` 使用 `parallel_unsigned_compare`；`u_parameter_bases_equal` 使用 `parallel_equal`；`u_parameter_row_end` 使用 `vector_parameter_row_end`；`u_write_origin` 使用 `vector_read_address_add`。

![窗口请求进入队列和前端](../figures/conv-vector/window-request-flow.png)

图源：[window-request-flow.drawio](../figures/conv-vector/window-request-flow.drawio)；[SVG](../figures/conv-vector/window-request-flow.svg)。图示未发生错误、请求资格保持有效的正常路径；窗口队列保存描述符和标签，按队列顺序向前端提交，前端负责读取并生成数据。

![窗口响应接收和输入槽更新](../figures/conv-vector/window-response-flow.png)

图源：[window-response-flow.drawio](../figures/conv-vector/window-response-flow.drawio)；[SVG](../figures/conv-vector/window-response-flow.svg)。响应在 `win_rsp_valid && win_rsp_ready` 时接收，按标签、列和掩码更新向量输入槽；最后一拍触发槽状态和错误检查。窗口返回与计算可以并行，同槽位的释放和清除具有各自的更新优先级；就绪后是否发射计算仍需检查当前控制状态和操作数条件。

该模块生成 DMA 描述符、窗口请求、地址偏移和坐标边界，同时维护输入窗口槽位的预留与就绪状态。`i_start`、`i_cfg`、`i_c` 和控制器状态提供任务及执行上下文；`o_dma_conv_enable`、`o_dma_range_enable`、`o_dma_conv_cfg`、`o_dma_range_base`、`o_dma_range_end` 提供 DMA 配置；`o_rd_start`、`o_rd_im2col`、`o_rd_p0`、`o_rd_q0`、`o_rd_base_addr`、`o_rd_row_stride`、`o_rd_rows_to_read`、`o_rd_valid_cols`、`o_rd_burst_len_m1`、`o_rd_use_16bits` 提供读取启动与描述符，`i_rd_req && i_rd_granted` 产生 `o_rd_start`。

`o_win_req_valid && i_win_req_ready` 提交窗口请求，`o_win_req_p0`、`o_win_req_q0`、`o_win_req_cols` 和 `o_win_req_tag` 描述请求；`i_win_rsp_valid && o_win_rsp_ready` 接收响应，响应标签、掩码、最后一次响应的标志和错误分别由 `i_win_rsp_tag`、`i_win_rsp_mask`、`i_win_rsp_last`、`i_win_rsp_error` 提供。模块统计有效元素数，并在接收最后一次响应时检查数量与错误；计算使用完槽位后将其释放。参数 `p_registered_read_phase` 选择直接计算或已保存的读取模式检查结果，其他参数指定通道、数据总线、窗口和存储尺寸。`clk` 为时钟，`rst_n` 为低有效复位。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 提供地址模块工作时钟。 |
| `rst_n` | 输入 | 1 | 提供低有效复位。 |
| `i_start` | 输入 | 1 | 提交新的向量任务。 |
| `i_cfg` | 输入 | `$bits(vector_engine_cfg_t)` | 提供待接收任务配置。 |
| `i_dma_cfg_ready` | 输入 | 1 | 指示共享 DMA 可接收配置。 |
| `o_dma_conv_enable` | 输出 | 1 | 指示 DMA 使用卷积窗口展开。 |
| `o_dma_range_enable` | 输出 | 1 | 指示 DMA 启用读取范围检查。 |
| `o_dma_conv_cfg` | 输出 | `$bits(conv_cfg_t)` | 提供 DMA 卷积窗口配置。 |
| `o_dma_range_base` | 输出 | 32 位 × 4 | 提供 DMA 读取范围起始地址。 |
| `o_dma_range_end` | 输出 | 33 位 × 4 | 提供 DMA 读取范围不包含的右端点。 |
| `o_win_req_valid` | 输出 | 1 | 指示窗口读取请求有效。 |
| `i_win_req_ready` | 输入 | 1 | 指示窗口前端可接收请求。 |
| `o_win_req_p0` | 输出 | 32 | 提供请求的线性输出位置起点。 |
| `o_win_req_q0` | 输出 | 32 | 提供请求的累加位置起点。 |
| `o_win_req_cols` | 输出 | 32 | 提供请求的有效通道数。 |
| `o_win_req_tag` | 输出 | 2 | 提供请求分配的输入槽标签。 |
| `i_win_rsp_valid` | 输入 | 1 | 指示窗口响应有效。 |
| `o_win_rsp_ready` | 输出 | 1 | 指示可接收窗口响应。 |
| `i_win_rsp_tag` | 输入 | 2 | 指示响应所属输入槽。 |
| `i_win_rsp_mask` | 输入 | `p_window_lanes` | 标记响应中的有效通道。 |
| `i_win_rsp_last` | 输入 | 1 | 标记窗口请求的末次响应。 |
| `i_win_rsp_error` | 输入 | 1 | 报告窗口读取错误。 |
| `i_win_busy` | 输入 | 1 | 指示窗口前端存在未完成请求。 |
| `i_weight_read_valid` | 输入 | 1 | 指示共享权重返回有效。 |
| `i_ps_read_valid` | 输入 | 1 | 指示共享部分和返回有效。 |
| `i_rd_req` | 输入 | 1 | 指示向共享 DMA 申请读取资源。 |
| `o_rd_start` | 输出 | 1 | 启动已授权的 DMA 读取。 |
| `i_rd_granted` | 输入 | 1 | 指示共享 DMA 读取资源已授权。 |
| `o_rd_im2col` | 输出 | 1 | 指示 DMA 读取是否使用卷积展开。 |
| `o_rd_p0` | 输出 | 32 | 提供 DMA 卷积读取输出位置起点。 |
| `o_rd_q0` | 输出 | 32 | 提供 DMA 卷积读取的累加位置起点。 |
| `o_rd_base_addr` | 输出 | 32 | 提供 DMA 读取字节起始地址。 |
| `o_rd_row_stride` | 输出 | 32 | 提供 DMA 相邻读取行的字节步长。 |
| `o_rd_rows_to_read` | 输出 | 32 | 提供 DMA 读取行数。 |
| `o_rd_valid_cols` | 输出 | 32 | 提供读取行的有效列数。 |
| `o_rd_burst_len_m1` | 输出 | 8 | 提供 DMA 每行读取的突发拍数减一。 |
| `o_rd_use_16bits` | 输出 | 1 | 指示 DMA 返回采用 16 位元素。 |
| `i_rd_busy` | 输入 | 1 | 指示 DMA 读取正在进行。 |
| `i_rd_done` | 输入 | 1 | 指示 DMA 读取完成。 |
| `i_rd_valid` | 输入 | 1 位 × `p_bus_width/8` | 标记 DMA 返回通道有效。 |
| `i_rd_col_base` | 输入 | `$clog2(p_dma_size)` | 提供 DMA 返回数据的起始列。 |
| `i_rd_raw_data` | 输入 | `p_bus_width` | 提供 DMA 原始总线数据。 |
| `i_rd_raw_valid` | 输入 | 1 | 指示 DMA 原始数据有效。 |
| `i_wr_busy` | 输入 | 1 | 指示共享 DMA 写入正在进行。 |
| `i_read_done_q` | 输入 | 1 | 提供已保存的 DMA 读取完成状态。 |
| `i_state` | 输入 | 6 | 提供向量控制器状态。 |
| `i_state_soft_lut_read` | 输入 | 1 | 指示当前正在读取 Softmax 指数表。 |
| `i_state_pool_read` | 输入 | 1 | 指示当前正在读取池化输入。 |
| `i_state_failed` | 输入 | 1 | 指示控制器正在处理错误。 |
| `i_state_compute_commit` | 输入 | 1 | 指示当前计算结果提交阶段。 |
| `i_state_dw_execute` | 输入 | 1 | 指示当前深度卷积发射阶段。 |
| `i_state_output_init` | 输入 | 1 | 指示当前输出分块初始化。 |
| `i_state_dw_finish` | 输入 | 1 | 指示深度卷积输出位置完成阶段。 |
| `i_window_fetch_phase` | 输入 | 1 | 指示当前状态允许窗口预取。 |
| `i_load_kind` | 输入 | 3 | 指定 DMA 加载数据类型。 |
| `i_load_read_select` | 输入 | 6 | 选择各类读取来源。 |
| `i_c` | 输入 | `$bits(vector_engine_cfg_t)` | 提供已保存的任务配置。 |
| `i_spatial` | 输入 | 1 | 指示深度卷积或空间池化任务。 |
| `i_depthwise` | 输入 | 1 | 指示八位深度卷积任务。 |
| `i_vector_hadamard` | 输入 | 1 | 指示向量逐元素乘法任务。 |
| `i_add_s8` | 输入 | 1 | 指示量化八位向量加法任务。 |
| `i_binary_vector` | 输入 | 1 | 指示任务需要两路向量输入。 |
| `i_softmax_s8` | 输入 | 1 | 指示八位 Softmax 任务。 |
| `o_channels` | 输出 | 32 | 提供空间任务通道总数。 |
| `i_position` | 输入 | 32 | 指定当前输出空间位置。 |
| `i_channel_base` | 输入 | 16 | 指定当前分块首通道。 |
| `i_active` | 输入 | `p_active_count_w` | 提供当前分块有效元素数。 |
| `i_taps` | 输入 | `p_tap_count_w` | 提供核或池化窗口位置总数。 |
| `i_ox` | 输入 | 16 | 提供当前输出横坐标。 |
| `o_fetch_ox_next` | 输出 | 16 | 提供预取扫描的下一输出横坐标。 |
| `i_kx` | 输入 | `p_tap_count_w` | 提供当前核横坐标。 |
| `i_kernel_last_column` | 输入 | `p_tap_count_w` | 提供核末列坐标。 |
| `i_tap` | 输入 | `p_tap_count_w` | 提供当前核线性位置。 |
| `i_valid_taps` | 输入 | `p_tap_count_w` | 提供已累计的有效窗口位置数。 |
| `i_vector_offset` | 输入 | 32 | 提供当前向量分块的元素偏移。 |
| `o_channel_remaining` | 输出 | 32 | 提供当前通道起点后的剩余通道数。 |
| `o_channel_next` | 输出 | 16 | 提供下一分块首通道。 |
| `o_channel_has_more` | 输出 | 1 | 指示当前分块后仍有空间通道。 |
| `o_vector_next_active` | 输出 | `p_active_count_w` | 提供下一向量分块有效元素数。 |
| `o_vector_has_more` | 输出 | 1 | 指示当前分块后仍有向量元素。 |
| `i_compute_index` | 输入 | `p_tile_index_w` | 提供当前计算组首元素索引。 |
| `o_compute_group_last_q` | 输出 | 1 | 提供已保存的计算组末项条件。 |
| `o_pool_pixel_has_more_q` | 输出 | 1 | 提供已保存的池化批次后续像素条件。 |
| `i_fetch_tap_offset` | 输入 | 32 | 提供预取核位置的通道偏移。 |
| `i_position_offset` | 输入 | 32 | 提供当前输出位置的字节偏移。 |
| `i_pool_byte_offset` | 输入 | 32 | 提供池化批次相对输入基址的偏移。 |
| `o_fetch_position_next` | 输出 | 32 | 提供下一预取线性输出位置。 |
| `o_fetch_tap_offset_next` | 输出 | 32 | 提供下一预取核位置通道偏移。 |
| `o_position_offset_next` | 输出 | 32 | 提供下一输出位置字节偏移。 |
| `o_pool_byte_offset_next` | 输出 | 32 | 提供下一池化批次字节偏移。 |
| `o_vector_offset_next` | 输出 | 32 | 提供下一向量分块元素偏移。 |
| `o_add_input_sum` | 输出 | 有符号 32 位 | 提供八位加法两路缩放输入的和。 |
| `o_parameter_row_last_fire` | 输出 | 1 | 指示本拍参数数据结束当前行。 |
| `o_parameter_three_rows` | 输出 | 1 | 指示偏置、乘数和移位数组可由三行读取。 |
| `o_parameter_two_rows` | 输出 | 1 | 指示乘数和移位数组可由两行读取。 |
| `i_shared_weight_write_pending` | 输入 | 1 | 指示共享权重写入待完成。 |
| `i_tap_last_modulo` | 输入 | 1 | 提供保存的核末项标志。 |
| `i_add_scaled_a` | 输入 | 有符号 32 位 | 提供保存的第一路加法缩放值。 |
| `i_add_rounded` | 输入 | 有符号 64 位 | 提供保存的加法舍入中间值。 |
| `i_input_y` | 输入 | 有符号 34 位 | 提供当前输入纵坐标。 |
| `i_input_x` | 输入 | 有符号 34 位 | 提供当前输入横坐标。 |
| `i_input_origin_x` | 输入 | 有符号 34 位 | 提供输出窗口起点横坐标。 |
| `i_input_origin_y` | 输入 | 有符号 34 位 | 提供输出窗口起点纵坐标。 |
| `o_param_bad` | 输出 | 1 | 指示运行参数或地址检查错误。 |
| `o_dw_in_bounds` | 输出 | 1 | 指示深度卷积采样坐标在输入范围内。 |
| `o_output_last_column` | 输出 | 16 | 提供输出图像末列坐标。 |
| `i_checked_range_end` | 输入 | 33 位 × 4 | 提供检查后的读取区间右端点。 |
| `o_global_pool` | 输出 | 1 | 指示池化窗口覆盖整个输入图像。 |
| `i_position_count` | 输入 | 64 | 提供输出空间位置总数。 |
| `i_config_check_done` | 输入 | 1 | 指示配置检查完成。 |
| `i_dw_issue_fire` | 输入 | 1 | 指示本拍接收深度卷积乘加输入。 |
| `i_dw_group_last` | 输入 | 1 | 指示当前深度卷积输入为本次通道分块的末组。 |
| `i_dw_tap_advance` | 输入 | 1 | 指示深度卷积推进核位置。 |
| `i_dw_snapshot_fire` | 输入 | 1 | 指示保存完整深度卷积输出快照。 |
| `i_dw_shared_inflight` | 输入 | 2 | 提供共享量化在途请求数。 |
| `i_writeback_busy` | 输入 | 1 | 指示结果写回仍有待处理工作。 |
| `o_avg_power_two` | 输出 | 1 | 指示平均池化除数为二的整数次幂。 |
| `o_avg_shift` | 输出 | 6 | 提供二次幂平均池化右移位数。 |
| `i_input_range_mode` | 输入 | 1 | 选择输入张量读取区间模式。 |
| `i_read_bank` | 输入 | 2 | 指定计算读取的输入槽。 |
| `i_wf_bank` | 输入 | 2 | 指定窗口预取分配的输入槽。 |
| `o_input_bank_mask` | 输出 | 2 | 提供槽号循环推进的掩码。 |
| `o_input_ready` | 输出 | 4 | 指示四个输入槽的数据就绪状态。 |
| `o_input_reserved` | 输出 | 4 | 指示四个输入槽的请求预留状态。 |
| `o_input_drain_ready` | 输出 | 1 | 指示输入、共享存储及写回已排空。 |
| `o_input_read_base` | 输出 | `p_input_index_w` | 提供计算读取槽的存储起点。 |
| `o_input_response_base` | 输出 | `p_input_index_w` | 提供当前响应槽的存储起点。 |
| `i_window_received` | 输入 | 32 | 提供当前窗口已接收的元素数。 |
| `o_window_count_o_sum` | 输出 | 32 | 提供计入本拍通道后的接收总数。 |
| `o_window_response_fire` | 输出 | 1 | 指示本拍接收窗口响应。 |
| `o_window_request_fire` | 输出 | 1 | 指示本拍提交窗口请求。 |
| `o_window_fetch_advance` | 输出 | 1 | 指示窗口预取扫描可推进。 |
| `o_window_response_fault` | 输出 | 1 | 指示窗口错误或接收数量不符。 |
| `i_window_write_pending` | 输入 | 1 | 指示已接收窗口数据尚待写入。 |
| `i_fetch_position` | 输入 | 32 | 提供预取线性输出位置。 |
| `i_fetch_ox` | 输入 | 16 | 提供预取输出横坐标。 |
| `i_fetch_x` | 输入 | 有符号 34 位 | 提供预取输入横坐标。 |
| `i_fetch_y` | 输入 | 有符号 34 位 | 提供预取输入纵坐标。 |
| `i_fetch_origin_x` | 输入 | 有符号 34 位 | 提供预取窗口起点横坐标。 |
| `i_fetch_origin_y` | 输入 | 有符号 34 位 | 提供预取窗口起点纵坐标。 |
| `o_coordinate_step_o_value` | 输出 | 34 位 × 8 | 提供八个并行坐标步进候选。 |
| `o_next_window_valid_q` | 输出 | 1 | 提供保存的下一窗口有效条件。 |
| `o_next_window_x` | 输出 | 有符号 34 位 | 提供下一窗口输入横坐标。 |
| `o_next_window_y` | 输出 | 有符号 34 位 | 提供下一窗口输入纵坐标。 |
| `o_kernel_column_end` | 输出 | 1 | 指示当前核横坐标到达末列。 |
| `o_padding_x_negative` | 输出 | 16 | 提供横向填充取负的低 16 位。 |
| `o_padding_y_negative` | 输出 | 16 | 提供纵向填充取负的低 16 位。 |
| `i_soft_lut_index_q` | 输入 | 8 | 提供保存的 Softmax 查表索引。 |
| `i_pool_taps_remaining` | 输入 | `p_tap_count_w` | 提供尚需读取的池化窗口位置数。 |
| `i_pool_pixels` | 输入 | `p_input_index_w+1` | 提供当前池化批次的像素数。 |
| `i_pool_received` | 输入 | `p_input_index_w+1` | 提供池化批次已接收元素数。 |
| `i_pool_pixel` | 输入 | `p_input_index_w+1` | 提供当前池化运算的像素索引。 |
| `i_pool_elements` | 输入 | `p_input_index_w+1` | 提供当前池化批次所需元素总数。 |
| `o_pool_next_elements` | 输出 | `p_input_index_w+1` | 提供下一池化批次所需元素数。 |
| `o_pool_next_pixels` | 输出 | `p_input_index_w+1` | 提供下一池化批次像素数。 |
| `i_pool_row_remaining` | 输入 | `p_input_index_w+1` | 提供当前池化读取行剩余字节数。 |
| `o_pool_beat_count` | 输出 | `p_bus_shift+1` | 提供本拍池化返回的有效元素数。 |
| `o_pool_read_complete_saved` | 输出 | 1 | 提供保存的池化读取完整条件。 |
| `o_position_next` | 输出 | 32 | 提供当前输出位置加一。 |
| `o_write_origin_next` | 输出 | 32 | 提供下一写回起始字节地址。 |

配置检查完成时保存坐标有效区间和输出末列；窗口的最后一次响应被接收后保存标签、错误和数量检查结果，下一周期产生 `o_window_response_fault`。槽位就绪与预留标志在上升沿更新。`o_input_drain_ready` 还检查 DMA、窗口、写回、共享权重和共享量化在途情况；启用共享存储时也等待共享存储返回有效位撤销。

![窗口请求及最后一次响应的数量错误示例](../figures/conv-vector/timing/window-handshake.png)

示例中 `rst_n=1`，请求和响应分别在对应 `valid` 与 `ready` 同时有效的上升沿传输。图中仅示出一个请求，深度卷积槽位暂不可写、随后释放；末次响应没有报告读取错误，但有效元素累计数量不符，因此接收边沿后的周期 `o_window_response_fault` 有效。请求和响应等待长度由实际就绪状态决定。图源及输出：[JSON5](../figures/conv-vector/timing/window-handshake.json5)、[SVG](../figures/conv-vector/timing/window-handshake.svg)、[HTML](../figures/conv-vector/timing/window-handshake.html)。

## 地址与窗口辅助模块

以下模块均无握手接口，输出根据当前输入组合产生。标为保留的时钟端口不参与计算。

### `vector_coordinate_bound`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_coordinate` | 输入 | 有符号 34 位 | 提供待检查坐标。 |
| `i_limit` | 输入 | 16 | 提供对应方向的图像尺寸。 |
| `o_in_bounds` | 输出 | 1 | 指示坐标非负且小于图像尺寸。 |

`i_coordinate` 为有符号 34 位坐标，`i_limit` 为无符号 16 位尺寸，`o_in_bounds` 表示坐标非负且严格小于尺寸。

### `vector_interval_bound`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_coordinate` | 输入 | 有符号 17 位 | 提供待检查坐标。 |
| `i_minimum` | 输入 | 有符号 17 位 | 提供包含在区间内的左端点。 |
| `i_maximum` | 输入 | 有符号 17 位 | 提供不包含在区间内的右端点。 |
| `o_inside` | 输出 | 1 | 指示坐标处于给定区间。 |

`i_coordinate`、`i_minimum`、`i_maximum` 均为有符号 17 位数，`o_inside` 表示坐标属于左闭右开区间 `[i_minimum, i_maximum)`。

### `vector_parameter_row_end`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_column_base` | 输入 | `p_column_width` | 提供本拍起始字节索引。 |
| `i_active` | 输入 | `p_active_width` | 提供本行四字节参数项数。 |
| `o_complete` | 输出 | 1 | 指示本拍覆盖参数行末尾。 |

`i_column_base` 为返回数据的起始字节索引，`i_active` 为参数项数，每项占四字节。`o_complete` 表示 `i_column_base + p_bus_bytes >= 4*i_active`。参数 `p_column_width`、`p_active_width` 和 `p_bus_bytes` 分别决定索引宽度、参数项数宽度和总线拍的字节数。

### `vector_read_address_select`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_lut_read` | 输入 | 1 | 选择 Softmax 查表读取。 |
| `i_pool_read` | 输入 | 1 | 选择池化输入读取。 |
| `i_load_base` | 输入 | 32 | 提供普通读取字节基址。 |
| `i_load_offset` | 输入 | 32 | 提供普通读取字节偏移。 |
| `i_lut_base` | 输入 | 32 | 提供指数查找表字节基址。 |
| `i_lut_index` | 输入 | 8 | 提供四字节查表项索引。 |
| `i_pool_base` | 输入 | 32 | 提供池化输入字节基址。 |
| `i_pool_offset` | 输入 | 32 | 提供池化输入字节偏移。 |
| `i_pool_channel` | 输入 | 16 | 提供池化输入通道偏移。 |
| `o_base` | 输出 | 32 | 输出所选字节基址。 |
| `o_offset` | 输出 | 32 | 输出所选字节偏移。 |
| `o_channel` | 输出 | 16 | 输出所选通道偏移。 |

该模块选择三组读取地址。`i_lut_read`、`i_pool_read` 分别选择查找表和池化路径；`i_load_base`、`i_load_offset` 为普通读取地址分量；`i_lut_base`、`i_lut_index` 为查表地址和四字节表项索引；`i_pool_base`、`i_pool_offset`、`i_pool_channel` 为池化路径地址分量。输出 `o_base`、`o_offset`、`o_channel` 分别为选中的基址、偏移和通道偏移。查表优先于池化，查表偏移为 `i_lut_index << 2`；普通读取和查表的通道偏移为零。

### `vector_read_address_add`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 保留时钟接口。 |
| `i_base` | 输入 | 32 | 提供读取字节基址。 |
| `i_offset` | 输入 | 32 | 提供相对基址的字节偏移。 |
| `i_channel` | 输入 | 16 | 提供通道字节偏移。 |
| `o_address` | 输出 | 32 | 输出地址和的低 32 位。 |
| `o_carry` | 输出 | 2 | 输出完整地址和的高两位。 |

`i_base`、`i_offset` 为 32 位字节地址分量，`i_channel` 为 16 位偏移。三者相加的低 32 位输出到 `o_address`，高两位输出到 `o_carry`。`clk` 为保留接口；`p_preserve_groups` 控制加法器分组实现。

### `vector_window_bounds`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_x` | 输入 | 有符号 34 位 | 提供窗口横坐标。 |
| `i_y` | 输入 | 有符号 34 位 | 提供窗口纵坐标。 |
| `i_width` | 输入 | 16 | 提供图像列数。 |
| `i_height` | 输入 | 16 | 提供图像行数。 |
| `o_in_bounds` | 输出 | 1 | 指示横纵坐标均在图像范围内。 |

`i_x`、`i_y` 为有符号 34 位窗口坐标，`i_width`、`i_height` 为无符号 16 位图像尺寸。当输入均为确定值时，模块通过高、低字节并行比较并检查高 18 位是否为零来判定是否越界（拒绝负数及超出 16 位范围的坐标）；当存在未知位时则回退至完整有符号四态比较，最终仅在两个坐标均非负且严格小于对应尺寸时输出有效的 `o_in_bounds`。

### `vector_window_count_add`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_value` | 输入 | `p_width` | 提供当前接收元素计数。 |
| `i_increment` | 输入 | `p_increment_width` | 提供本拍有效元素数量。 |
| `o_sum` | 输出 | `p_width` | 输出定宽计数和。 |

`i_value` 为当前计数，`i_increment` 为当前返回的元素数量，`o_sum` 为定宽加法结果，超出 `p_width` 的进位被舍弃。`p_width` 和 `p_increment_width` 分别控制计数宽度和增量宽度。

### `vector_window_count_group`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_prefix` | 输入 | 1 | 指示更低的高位组均传播进位。 |
| `i_sum` | 输入 | `p_bits` | 提供当前计数位组。 |
| `i_carry` | 输入 | 1 | 提供低段加法进位。 |
| `o_sum` | 输出 | `p_bits` | 输出修正后的计数位组。 |

`i_sum[p_bits-1:0]` 为当前计数位组，`i_prefix` 表示更低的高位组均可传播进位，`i_carry` 为低段加法进位，`o_sum` 为更新后的位组。三个输入共同决定当前位组是否递增。

### `vector_window_request_qualify`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_idle` | 输入 | 1 | 指示槽位空闲且满足请求条件。 |
| `i_release_enabled` | 输入 | 1 | 允许槽位释放后立即接收请求。 |
| `i_release` | 输入 | 1 | 指示本拍释放槽位。 |
| `o_valid` | 输出 | 1 | 指示槽位空闲，或允许在本周期释放槽位后接收请求。 |

`i_idle` 表示槽位空闲且满足请求条件，`i_release_enabled` 允许本拍释放后接收请求，`i_release` 表示槽位本拍释放。输出 `o_valid = i_idle || (i_release_enabled && i_release)`。
