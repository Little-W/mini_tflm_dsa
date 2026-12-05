# 向量任务控制

下文的激活限幅表示：小于配置下限时取下限，大于配置上限时取上限，其余值保持不变。

### `vector_engine_control`

![核位置与纵坐标选择的实例连接](../figures/conv-vector/tap-select-ports.png)

图源：[tap-select-ports.drawio](../figures/conv-vector/tap-select-ports.drawio)；[SVG](../figures/conv-vector/tap-select-ports.svg)。两条选择信号分别为 `tap_weight_select` 和 `tap_y_select`，其对应候选数据与选择结果分别连接两个 `onehot_mux`。其他直接实例包括 `vector_engine_error_select` 类型的 `u_error_select` 和 `unsigned_compare` 类型的 `u_next_position_compare`。

![任务接收与配置检查](../figures/conv-vector/control-check-flow.png)

图源：[control-check-flow.drawio](../figures/conv-vector/control-check-flow.drawio)；[SVG](../figures/conv-vector/control-check-flow.svg)。任务在 `IDLE` 接收；检查器就绪后进入 `CHECK_WAIT`，检查完成且无错误时保存检查结果并进入 `CONFIGURE`。

![DMA 配置与执行类型选择](../figures/conv-vector/control-configure-flow.png)

图源：[control-configure-flow.drawio](../figures/conv-vector/control-configure-flow.drawio)；[SVG](../figures/conv-vector/control-configure-flow.svg)。`CONFIGURE` 中 `dma_cfg_valid` 有效，等待 `dma_cfg_ready`，随后根据 `spatial` 选择空间任务或向量任务的初始化状态。

![DMA 操作数读取与检查](../figures/conv-vector/control-load-flow.png)

图源：[control-load-flow.drawio](../figures/conv-vector/control-load-flow.drawio)；[SVG](../figures/conv-vector/control-load-flow.svg)。`LOAD_REQ` 保持读取请求直到 `rd_granted`；读取完成时保存 `read_error_q`，在 `LOAD_VERIFY` 使用 `load_completion_error || param_bad_seen` 检查错误。无错误时按下表选择后续状态。

| `load_kind` | 后续选择 |
|---|---|
| `LD_WEIGHT` | `c.bias_base == 0` 时选择 `LD_MULT`，否则选择 `LD_BIAS`，返回 `LOAD_REQ`。 |
| `LD_BIAS` | 选择 `LD_MULT`，返回 `LOAD_REQ`。 |
| `LD_MULT` | 选择 `LD_SHIFT`，返回 `LOAD_REQ`。 |
| `LD_SHIFT` | 转入 `OUTPUT_INIT`。 |
| `LD_A` | `binary_vector` 时选择 `LD_B` 并返回 `LOAD_REQ`；否则 `softmax_s8` 时转入 `SOFT_START`，其余转入 `EXECUTE`。 |
| `LD_B` | `add_s8` 时转入 `ADD_MULT`，其余转入 `EXECUTE`。 |
| 其他 | 转入 `FAILED`。 |

![正常结束与完成响应](../figures/conv-vector/control-drain-flow.png)

图源：[control-drain-flow.drawio](../figures/conv-vector/control-drain-flow.drawio)；[SVG](../figures/conv-vector/control-drain-flow.svg)。`DRAIN` 的排空条件是 `!writeback_busy && !win_busy && input_reserved == 0 && !q_active && !dw_work_pending && dma_cfg_ready`；条件同时满足后进入 `DONE`，完成响应保持至 `done_ready` 有效。

![错误状态的排空处理](../figures/conv-vector/control-failed-flow.png)

图源：[control-failed-flow.drawio](../figures/conv-vector/control-failed-flow.drawio)；[SVG](../figures/conv-vector/control-failed-flow.svg)。`input_drain_ready` 对应输入端口 `i_input_drain_ready`；其有效的上升沿清除 `q_active` 和 `q_valid`，并进入 `DONE`。写回、窗口响应及共享存储错误的全局处理也可能在运行期间使控制器转入 `FAILED`。

该模块保存任务配置、运算类型、当前状态、输出位置、通道分块、核位置和量化流水状态。`i_start` 在空闲状态提交 `i_cfg`，`o_ready` 表示空闲；`o_done_valid` 表示任务结束并保持到 `i_done_ready`，`o_error` 提供错误编码。`o_dma_cfg_valid` 与 `i_dma_cfg_ready` 完成 DMA 配置握手；`o_rd_req` 请求读取资源，`i_rd_granted` 表示获得授权。DMA 完成和错误由 `i_rd_done`、`i_rd_error`、`i_wr_done`、`i_wr_error` 输入，并在内部寄存后输出给其他逻辑。

控制器按配置检查、DMA 配置、分块初始化、数据加载、计算和写回的顺序运行。深度卷积在 `DW_EXECUTE` 逐组发射操作数，在 `DW_FINISH` 保存输出快照；普通空间计算通过 `TAP_CHECK` 和 `WINDOW_WAIT` 等待有效输入。向量结果可逐元素写出，也可串行求和或计算极值；Softmax 查表通过 DMA 读取。写回、窗口或共享存储错误将控制器带入 `FAILED`，等待 `i_input_drain_ready` 后进入完成状态。`clk` 为时钟，`rst_n` 为低有效异步复位。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 提供控制器工作时钟。 |
| `rst_n` | 输入 | 1 | 提供低有效异步复位。 |
| `i_start` | 输入 | 1 | 提交新的向量任务。 |
| `i_cfg` | 输入 | `$bits(vector_engine_cfg_t)` | 提供待接收的任务配置。 |
| `o_ready` | 输出 | 1 | 指示控制器可接收任务。 |
| `o_done_valid` | 输出 | 1 | 指示任务完成响应有效。 |
| `i_done_ready` | 输入 | 1 | 指示调用方接收完成响应。 |
| `o_error` | 输出 | 2 | 提供任务错误编码。 |
| `o_dma_cfg_valid` | 输出 | 1 | 指示 DMA 读取配置有效。 |
| `i_dma_cfg_ready` | 输入 | 1 | 指示 DMA 可接收配置。 |
| `i_win_rsp_last` | 输入 | 1 | 指示窗口请求的末次响应。 |
| `i_win_busy` | 输入 | 1 | 指示窗口前端存在未完成请求。 |
| `i_quant_req_accumulator` | 输入 | 有符号 32 位 × `p_tile` | 提供深度卷积各通道量化输入。 |
| `i_storage_error` | 输入 | 1 | 报告共享操作数存储错误。 |
| `o_rd_req` | 输出 | 1 | 请求共享 DMA 读取资源。 |
| `i_rd_granted` | 输入 | 1 | 指示共享 DMA 已授权读取。 |
| `i_rd_done` | 输入 | 1 | 指示当前 DMA 读取完成。 |
| `i_rd_error` | 输入 | 1 | 报告当前 DMA 读取错误。 |
| `i_rd_raw_data` | 输入 | `p_bus_width` | 提供 DMA 原始总线数据。 |
| `i_rd_raw_valid` | 输入 | 1 | 指示 DMA 原始数据有效。 |
| `i_wr_done` | 输入 | 1 | 指示当前 DMA 写入完成。 |
| `i_wr_error` | 输入 | 1 | 报告当前 DMA 写入错误。 |
| `o_read_done_q` | 输出 | 1 | 提供寄存的 DMA 读取完成状态。 |
| `o_read_error_q` | 输出 | 1 | 提供寄存的 DMA 读取错误状态。 |
| `o_write_response_done_q` | 输出 | 1 | 提供寄存的 DMA 写入完成状态。 |
| `o_write_response_error_q` | 输出 | 1 | 提供寄存的 DMA 写入错误状态。 |
| `o_state` | 输出 | 6 | 提供当前控制器状态编码。 |
| `o_state_failed` | 输出 | 1 | 指示控制器正在处理任务错误。 |
| `o_state_compute_commit` | 输出 | 1 | 指示当前计算结果提交阶段。 |
| `o_state_pool_store` | 输出 | 1 | 指示池化结果保存阶段。 |
| `o_state_dw_execute` | 输出 | 1 | 指示深度卷积计算发射阶段。 |
| `o_state_weight_read_phase` | 输出 | 1 | 指示当前阶段允许准备权重读取。 |
| `o_state_weight_zero_address` | 输出 | 1 | 指示当前阶段读取首核位置权重。 |
| `o_state_output_init` | 输出 | 1 | 指示当前输出分块初始化。 |
| `o_state_vector_init` | 输出 | 1 | 指示当前向量分块初始化。 |
| `o_state_dw_finish` | 输出 | 1 | 指示深度卷积输出位置完成阶段。 |
| `o_window_fetch_phase` | 输出 | 1 | 指示当前状态允许窗口预取。 |
| `o_state_soft_lut_read` | 输出 | 1 | 指示当前正在读取 Softmax 指数表。 |
| `o_state_pool_read` | 输出 | 1 | 指示当前正在读取池化输入。 |
| `o_load_kind` | 输出 | 3 | 指定当前 DMA 加载数据类型。 |
| `o_load_read_select` | 输出 | 6 | 选择各类读取来源。 |
| `o_c` | 输出 | `$bits(vector_engine_cfg_t)` | 提供保存的任务配置。 |
| `o_spatial` | 输出 | 1 | 指示深度卷积或空间池化任务。 |
| `o_depthwise` | 输出 | 1 | 指示八位深度卷积任务。 |
| `o_binary_vector` | 输出 | 1 | 指示任务需要两路向量输入。 |
| `o_add_s8` | 输出 | 1 | 指示量化八位向量加法任务。 |
| `o_softmax_s8` | 输出 | 1 | 指示八位 Softmax 任务。 |
| `o_byte_output` | 输出 | 1 | 指示结果按八位元素写回。 |
| `o_avg_pool` | 输出 | 1 | 指示平均池化任务。 |
| `o_max_pool` | 输出 | 1 | 指示最大值池化任务。 |
| `o_min_pool` | 输出 | 1 | 指示最小值池化任务。 |
| `o_vector_max` | 输出 | 1 | 指示向量最大值计算。 |
| `o_vector_min` | 输出 | 1 | 指示向量最小值计算。 |
| `o_vector_hadamard` | 输出 | 1 | 指示向量逐元素乘法。 |
| `i_channels` | 输入 | 32 | 提供空间任务的通道总数。 |
| `o_position` | 输出 | 32 | 提供当前线性输出位置。 |
| `o_position_is_last` | 输出 | 1 | 指示当前输出位置是任务末项。 |
| `o_channel_base` | 输出 | 16 | 提供当前分块首通道。 |
| `o_active` | 输出 | `p_active_count_w` | 提供当前分块有效元素数。 |
| `o_active_lane_mask` | 输出 | `p_tile` | 标记当前分块的有效通道。 |
| `o_taps` | 输出 | `p_tap_count_w` | 提供核或池化窗口位置总数。 |
| `o_ox` | 输出 | 16 | 提供当前输出横坐标。 |
| `o_oy` | 输出 | 16 | 提供当前输出纵坐标。 |
| `i_fetch_ox_next` | 输入 | 16 | 提供下一预取输出横坐标。 |
| `i_ox_next` | 输入 | 16 | 提供下一计算输出横坐标。 |
| `i_oy_next` | 输入 | 16 | 提供下一计算输出纵坐标。 |
| `o_kx` | 输出 | `p_tap_count_w` | 提供当前核横坐标。 |
| `o_kernel_last_column` | 输出 | `p_tap_count_w` | 提供核末列坐标。 |
| `o_tap` | 输出 | `p_tap_count_w` | 提供当前计算核位置。 |
| `o_load_tap` | 输出 | `p_tap_count_w` | 提供 DMA 权重加载核位置。 |
| `o_valid_taps` | 输出 | `p_tap_count_w` | 提供已累计的有效窗口位置数。 |
| `o_vector_offset` | 输出 | 32 | 提供当前向量分块元素偏移。 |
| `i_channel_remaining` | 输入 | 32 | 提供剩余空间通道数。 |
| `i_channel_next` | 输入 | 16 | 提供下一分块首通道。 |
| `i_channel_has_more` | 输入 | 1 | 指示当前分块后仍有空间通道。 |
| `i_vector_next_active` | 输入 | `p_active_count_w` | 提供下一向量分块有效元素数。 |
| `i_vector_has_more` | 输入 | 1 | 指示当前分块后仍有向量元素。 |
| `o_compute_index` | 输出 | `p_tile_index_w` | 提供当前计算组首元素索引。 |
| `o_quant_index` | 输出 | `p_tile_index_w` | 提供串行量化元素索引。 |
| `o_reduce_index` | 输出 | `p_tile_index_w` | 提供串行计算的元素索引。 |
| `o_compute_pool_group` | 输出 | `p_pool_group_count` | 选择当前池化并行计算组。 |
| `i_compute_group_last_q` | 输入 | 1 | 提供保存的计算组末项条件。 |
| `i_pool_pixel_has_more_q` | 输入 | 1 | 提供保存的池化后续像素条件。 |
| `o_fetch_tap_offset` | 输出 | 32 | 提供预取核位置的通道偏移。 |
| `o_position_offset` | 输出 | 32 | 提供当前输出位置字节偏移。 |
| `o_pool_byte_offset` | 输出 | 32 | 提供池化批次字节偏移。 |
| `i_fetch_position_next` | 输入 | 32 | 提供下一预取线性输出位置。 |
| `i_fetch_tap_offset_next` | 输入 | 32 | 提供下一预取核位置通道偏移。 |
| `i_position_offset_next` | 输入 | 32 | 提供下一输出位置字节偏移。 |
| `i_pool_byte_offset_next` | 输入 | 32 | 提供下一池化批次字节偏移。 |
| `i_vector_offset_next` | 输入 | 32 | 提供下一向量分块元素偏移。 |
| `i_weight_row_last_fire` | 输入 | 1 | 指示权重返回结束当前核位置。 |
| `i_parameter_row_last_fire` | 输入 | 1 | 指示参数返回结束当前数组行。 |
| `i_parameter_three_rows` | 输入 | 1 | 指示偏置、乘数及移位可由三行读取。 |
| `i_parameter_two_rows` | 输入 | 1 | 指示乘数及移位可由两行读取。 |
| `i_weight_tap_nxt` | 输入 | `p_tap_count_w` | 提供当前核位置加一。 |
| `i_weight_tap_after_next` | 输入 | `p_tap_count_w` | 提供当前核位置加二。 |
| `o_weight_prefetch_q` | 输出 | `p_tap_count_w` | 提供保存的下一权重预取位置。 |
| `i_tap_last_wide` | 输入 | 1 | 指示扩展位宽比较得到核末项。 |
| `o_tap_last_modulo` | 输出 | 1 | 提供随核位置保存的末项标志。 |
| `i_tap_last_config` | 输入 | 1 | 提供新配置核元素数的末项条件。 |
| `i_tap_last_zero` | 输入 | 1 | 指示核位置归零后即为末项。 |
| `i_tap_last_increment` | 输入 | 1 | 指示核位置递增后成为末项。 |
| `o_pe_op` | 输出 | 3 | 提供计算单元的操作码。 |
| `o_add_stage` | 输出 | 2 | 提供八位量化加法的当前缩放阶段。 |
| `o_add_scaled_a` | 输出 | 有符号 32 位 | 提供保存的第一路加法缩放值。 |
| `o_add_rounded` | 输出 | 有符号 64 位 | 提供保存的加法舍入中间值。 |
| `o_reduce_acc` | 输出 | 有符号 32 位 | 提供保存的串行累计值或极值。 |
| `i_reduce_next` | 输入 | 有符号 32 位 | 提供求和或极值单元的下一结果。 |
| `o_input_y` | 输出 | 有符号 34 位 | 提供当前输入纵坐标。 |
| `o_input_x` | 输出 | 有符号 34 位 | 提供当前输入横坐标。 |
| `o_input_origin_x` | 输出 | 有符号 34 位 | 提供输出窗口起点横坐标。 |
| `o_input_origin_y` | 输出 | 有符号 34 位 | 提供输出窗口起点纵坐标。 |
| `i_param_bad` | 输入 | 1 | 指示运行参数或地址检查错误。 |
| `i_dw_in_bounds` | 输入 | 1 | 指示深度卷积采样坐标在输入范围内。 |
| `i_output_last_column` | 输入 | 16 | 提供输出图像末列坐标。 |
| `i_global_pool` | 输入 | 1 | 指示池化窗口覆盖整个输入图像。 |
| `i_kernel_count` | 输入 | 64 | 提供检查后的核或窗口位置数。 |
| `i_position_count` | 输入 | 64 | 提供检查后的输出空间位置数。 |
| `i_config_check_ready` | 输入 | 1 | 指示配置检查器可接收任务。 |
| `i_config_check_done` | 输入 | 1 | 指示配置检查完成。 |
| `i_config_check_error` | 输入 | 1 | 指示配置检查失败。 |
| `o_q_accumulator` | 输出 | 有符号 32 位 | 提供当前量化流水累加输入。 |
| `o_q_multiplier` | 输出 | 有符号 32 位 | 提供随量化输入保存的乘数。 |
| `o_q_rounded` | 输出 | 有符号 64 位 | 提供量化乘积右移舍入中间值。 |
| `i_q_clamped_data` | 输入 | 有符号 32 位 | 提供量化偏移和激活限幅结果。 |
| `o_q_valid` | 输出 | 7 | 指示量化流水各阶段有效。 |
| `o_q_clamped_q` | 输出 | 8 | 提供保存的量化限幅字节。 |
| `o_q_issue` | 输出 | `p_tile_index_w` | 指定准备进入量化流水的通道。 |
| `o_q_count` | 输出 | `p_tile_index_w` | 提供当前批次量化通道数。 |
| `i_dw_issue_fire` | 输入 | 1 | 指示本拍接收深度卷积乘加输入。 |
| `i_dw_group_last` | 输入 | 1 | 指示深度卷积输入为末通道组。 |
| `i_dw_tap_advance` | 输入 | 1 | 指示深度卷积推进核位置。 |
| `i_dw_snapshot_fire` | 输入 | 1 | 指示保存完整深度卷积输出快照。 |
| `i_dw_quant_start` | 输入 | 1 | 指示开始处理一批深度卷积量化输入。 |
| `i_dw_quant_input_active` | 输入 | 1 | 指示当前深度卷积量化输入有效。 |
| `i_dw_group_pending` | 输入 | 1 | 指示仍有深度卷积通道组待完成。 |
| `i_dw_work_pending` | 输入 | 1 | 指示深度卷积计算或量化仍有待处理工作。 |
| `o_write_origin` | 输出 | 32 | 提供当前结果分块写回起始地址。 |
| `o_write_total` | 输出 | 32 | 提供当前结果分块写回字节数。 |
| `i_writeback_ready` | 输入 | 1 | 指示写回队列可接收请求。 |
| `i_writeback_done` | 输入 | 1 | 指示当前结果写回完成。 |
| `i_writeback_error` | 输入 | 1 | 报告当前结果写回错误。 |
| `i_writeback_busy` | 输入 | 1 | 指示结果写回仍在进行。 |
| `o_avg_negative` | 输出 | 1 | 指示平均池化累计值为负。 |
| `i_avg_power_two` | 输入 | 1 | 指示平均池化除数为二的整数次幂。 |
| `i_avg_done` | 输入 | 1 | 指示平均池化除法完成。 |
| `o_input_range_mode` | 输出 | 1 | 选择 DMA 输入张量读取范围模式。 |
| `o_read_bank` | 输出 | 2 | 指定当前计算读取的输入槽。 |
| `o_wf_bank` | 输出 | 2 | 指定窗口预取分配的输入槽。 |
| `i_input_bank_mask` | 输入 | 2 | 提供输入槽号循环推进掩码。 |
| `i_input_ready` | 输入 | 4 | 指示四个输入槽的数据就绪状态。 |
| `i_input_reserved` | 输入 | 4 | 指示四个输入槽的请求预留状态。 |
| `i_input_drain_ready` | 输入 | 1 | 指示输入、共享存储及写回已排空。 |
| `o_window_received` | 输出 | 32 | 提供当前窗口已接收元素数。 |
| `i_window_count_o_sum` | 输入 | 32 | 提供计入本拍通道后的接收总数。 |
| `i_window_response_fire` | 输入 | 1 | 指示本拍接收窗口响应。 |
| `i_window_request_fire` | 输入 | 1 | 指示本拍提交窗口请求。 |
| `i_window_fetch_advance` | 输入 | 1 | 指示窗口预取扫描可推进。 |
| `i_window_response_fault` | 输入 | 1 | 指示窗口错误或接收数量不符。 |
| `o_fetch_position` | 输出 | 32 | 提供预取线性输出位置。 |
| `o_fetch_ox` | 输出 | 16 | 提供预取输出横坐标。 |
| `o_fetch_x` | 输出 | 有符号 34 位 | 提供预取输入横坐标。 |
| `o_fetch_y` | 输出 | 有符号 34 位 | 提供预取输入纵坐标。 |
| `o_fetch_origin_x` | 输出 | 有符号 34 位 | 提供预取窗口起点横坐标。 |
| `o_fetch_origin_y` | 输出 | 有符号 34 位 | 提供预取窗口起点纵坐标。 |
| `i_coordinate_step_o_value` | 输入 | 34 位 × 8 | 提供八个并行坐标步进候选。 |
| `i_next_window_valid_q` | 输入 | 1 | 提供保存的下一窗口有效条件。 |
| `i_next_window_x` | 输入 | 有符号 34 位 | 提供下一窗口输入横坐标。 |
| `i_next_window_y` | 输入 | 有符号 34 位 | 提供下一窗口输入纵坐标。 |
| `i_kernel_column_end` | 输入 | 1 | 指示当前核横坐标到达末列。 |
| `i_padding_x_negative` | 输入 | 16 | 提供横向填充取负的低 16 位。 |
| `i_padding_y_negative` | 输入 | 16 | 提供纵向填充取负的低 16 位。 |
| `i_soft_ready` | 输入 | 1 | 指示 Softmax 计算器可接收任务。 |
| `i_soft_done` | 输入 | 1 | 指示 Softmax 计算完成。 |
| `i_soft_error` | 输入 | 2 | 提供 Softmax 错误状态。 |
| `i_soft_lut_req_valid` | 输入 | 1 | 指示 Softmax 指数查表请求有效。 |
| `i_soft_lut_index` | 输入 | 8 | 提供当前 Softmax 查表索引。 |
| `o_soft_lut_index_q` | 输出 | 8 | 提供保存的 Softmax 查表索引。 |
| `o_soft_lut_data` | 输出 | 32 | 提供保存的 DMA 指数表数据。 |
| `o_pool_taps_remaining` | 输出 | `p_tap_count_w` | 提供尚需读取的池化窗口位置数。 |
| `o_pool_pixels` | 输出 | `p_input_index_w+1` | 提供当前池化批次像素数。 |
| `o_pool_received` | 输出 | `p_input_index_w+1` | 提供池化批次已接收元素数。 |
| `o_pool_pixel` | 输出 | `p_input_index_w+1` | 提供当前池化运算的像素索引。 |
| `o_pool_elements` | 输出 | `p_input_index_w+1` | 提供当前池化批次所需元素总数。 |
| `i_pool_next_elements` | 输入 | `p_input_index_w+1` | 提供下一池化批次所需元素数。 |
| `i_pool_next_pixels` | 输入 | `p_input_index_w+1` | 提供下一池化批次像素数。 |
| `o_pool_input_index` | 输出 | `p_input_index_w+1` | 提供池化计算在输入缓存中的首元素。 |
| `o_pool_row_remaining` | 输出 | `p_input_index_w+1` | 提供当前池化读取行剩余字节数。 |
| `i_pool_response_fire` | 输入 | 1 | 指示本拍接收池化输入数据。 |
| `i_pool_beat_count` | 输入 | `p_bus_shift+1` | 提供本拍池化返回有效元素数。 |
| `i_pool_read_complete_saved` | 输入 | 1 | 提供保存的池化读取完整条件。 |
| `i_position_next` | 输入 | 32 | 提供当前输出位置加一。 |
| `i_write_origin_next` | 输入 | 32 | 提供下一写回起始字节地址。 |
| `i_serial_acc_read_data` | 输入 | 有符号 32 位 | 提供串行计算或量化操作的累计值。 |
| `i_params_o_multiplier` | 输入 | 有符号 32 位 | 提供串行量化当前通道乘数。 |
| `i_params_o_right_shift` | 输入 | 6 | 提供串行量化当前通道右移量。 |
| `i_rounding_result` | 输入 | 有符号 64 位 | 提供右移舍入结果。 |
| `o_q_right` | 输出 | 6 位 × 3 | 提供随量化数据推进的右移量。 |
| `o_q_index` | 输出 | `p_tile_index_w` 位 × 7 | 提供随量化数据推进的通道索引。 |

![控制器任务接收与完成握手示例](../figures/conv-vector/timing/task-handshake.png)

图中的 `start`、`ready`、`done_valid`、`done_ready` 分别对应本模块的 `i_start`、`o_ready`、`o_done_valid`、`i_done_ready`。断裂符号表示执行期间省略了可变数量的周期；完成信息保持至上升沿接收。图源及输出：[JSON5](../figures/conv-vector/timing/task-handshake.json5)、[SVG](../figures/conv-vector/timing/task-handshake.svg)、[HTML](../figures/conv-vector/timing/task-handshake.html)。

## 控制辅助模块

### `vector_engine_error_select`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_local` | 输入 | 2 | 提供本地错误编码。 |
| `i_idle` | 输入 | 1 | 指示控制器处于接收任务状态。 |
| `i_start` | 输入 | 1 | 指示开始接收新任务。 |
| `i_override` | 输入 | 1 | 指示需要优先记录的错误。 |
| `o_next` | 输出 | 2 | 输出下一拍错误编码。 |

`i_local[1:0]` 为本地错误编码，`i_idle` 与 `i_start` 表示空闲时接收新任务，`i_override` 为高优先级错误。输出 `o_next` 默认为 `i_local`；空闲时启动任务将其设为 `2'b00`；`i_override` 有效时设为 `2'b10`，优先于启动清零。该模块为组合逻辑。

### `vector_tap_update_select`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_state` | 输入 | 6 | 提供当前向量执行状态。 |
| `i_config_done` | 输入 | 1 | 指示配置检查完成。 |
| `i_config_error` | 输入 | 1 | 指示配置检查错误。 |
| `i_dw_advance` | 输入 | 1 | 指示深度卷积推进核位置。 |
| `i_tap_last_modulo` | 输入 | 1 | 指示当前深度卷积核位置为末项。 |
| `i_dw_snapshot` | 输入 | 1 | 指示深度卷积输出快照已接收。 |
| `i_position_more` | 输入 | 1 | 指示当前通道组仍有输出位置。 |
| `i_output_column_last` | 输入 | 1 | 指示当前输出位置处于行末列。 |
| `i_compute_group_last` | 输入 | 1 | 指示当前计算组为末组。 |
| `i_global_pool` | 输入 | 1 | 指示当前任务为全局池化。 |
| `i_spatial` | 输入 | 1 | 指示当前任务采用空间窗口。 |
| `i_tap_last_wide` | 输入 | 1 | 指示普通空间计算处于末核位置。 |
| `o_weight_select` | 输出 | 3 | 独热选择权重配置初值、核初值或下一核位置。 |
| `o_y_select` | 输出 | 3 | 独热选择原始、下一行或下一核纵坐标。 |

`i_state` 为 `vector_engine_control_pkg::state_t` 状态；`i_config_done`、`i_config_error` 表示配置检查结果；`i_dw_advance`、`i_tap_last_modulo`、`i_dw_snapshot` 控制深度卷积推进；`i_position_more`、`i_output_column_last`、`i_compute_group_last`、`i_global_pool`、`i_spatial`、`i_tap_last_wide` 描述输出位置和普通空间运算条件。组合输出 `o_weight_select[2:0]` 依次选择配置初值、核初值、下一核位置；`o_y_select[2:0]` 依次选择原始纵坐标、下一行纵坐标、下一核纵坐标。配置检查成功时选择权重配置初值；`OUTPUT_INIT` 初始化权重和纵坐标；执行中满足对应推进条件时选择下一核位置；深度卷积快照接收后根据是否存在后续位置及是否处于行末选择纵坐标。
