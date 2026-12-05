# 向量操作数存储

下文的 PE 表示执行乘加等运算的处理单元。

### `vector_engine_operand_store`

![八通道窗口有效位的分组选取](../figures/conv-vector/window-valid-ports.png)

图源：[window-valid-ports.drawio](../figures/conv-vector/window-valid-ports.drawio)；[SVG](../figures/conv-vector/window-valid-ports.svg)。当 `p_window_lanes == 8` 时，每个目标银行的 `g_window_bank[*].g_grouped_valid.g_half[*].u_select` 从四个有效位中选出一位；`g_window_bank_map.u_map` 生成对应的 `source_lane`，其低两位选择组内元素，高一位选择两个分组的结果。私有权重由 `g_private_weights.u_weights`（`vector_weight_store`）保存，量化参数由 `u_quant_params`（`vector_quant_params`）保存。

核位置与末项条件由 `u_weight_tap_increment`、`u_weight_prefetch_increment`、`u_tap_last_wide`、`u_tap_last_config`、`u_tap_last_zero` 和 `u_tap_last_increment` 计算；偏置数据保存在 `g_bias_storage[*].u_bias_storage`。

两个位置递增实例使用 `parallel_prefix_add`，四个末项检查实例使用 `add_equal`；偏置存储实例使用 `regfile`。

![窗口响应写入输入存储](../figures/conv-vector/window-bank-write-flow.png)

图源：[window-bank-write-flow.drawio](../figures/conv-vector/window-bank-write-flow.drawio)；[SVG](../figures/conv-vector/window-bank-write-flow.svg)。图示窗口响应的单个通道，`window_write_valid[lane]` 要求响应已接收、该通道的掩码有效且列索引位于 `active` 范围内。启用 `p_input_bank_storage` 时，响应边沿保存原始数据、银行位置及有效位，经过循环选择后在下一上升沿写入银行存储；关闭时由当拍组合选择直接写入输入寄存器。

该模块保存输入、第二路向量、权重、偏置、量化参数和累加结果，按计算组向 PE 输出操作数。窗口响应数据由 `i_win_rsp_col`、`i_win_rsp_data`、`i_win_rsp_mask` 和 `i_window_response_fire` 提供；DMA 格式化数据由 `i_rd_data`、`i_rd_valid`、`i_rd_col_base` 提供，原始数据和有效位由 `i_rd_raw_data`、`i_rd_raw_valid` 提供。`i_state`、`i_load_kind`、`i_c`、当前索引及运算类型控制数据接收和读取。`o_input_lane`、`o_rhs_lane`、`o_weight_lane`、`o_accum_lane` 分别输出当前计算组的输入、第二操作数、权重和累加初值。

`p_shared_storage_enable` 选择共享权重存储；启用时通过 `o_weight_read_en`、`o_weight_read_addr` 发出读取，使用 `i_weight_read_valid`、`i_weight_read_data` 接收结果，并通过 `o_weight_write_en`、`o_weight_write_addr`、`o_weight_write_data`、`o_weight_write_mask` 写入权重。未启用时使用内部 `vector_weight_store`。量化参数由内部 `vector_quant_params` 保存，提供串行参数和可选的并行参数输出。初始化、计算提交及结果字节写入分别更新累加存储；结果字节写入对低八位具有优先级。窗口数据在特定存储体配置下经过寄存后写入，`o_window_write_pending` 指示尚待写入的数据。`clk` 为时钟，`rst_n` 为低有效复位。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 提供存储工作时钟。 |
| `rst_n` | 输入 | 1 | 提供低有效复位。 |
| `i_win_rsp_col` | 输入 | 32 | 提供窗口响应起始通道索引。 |
| `i_win_rsp_data` | 输入 | 有符号 16 位 × `p_window_lanes` | 提供窗口响应通道数据。 |
| `i_win_rsp_mask` | 输入 | `p_window_lanes` | 指示窗口响应的有效通道。 |
| `o_quant_req_multiplier` | 输出 | 有符号 32 位 × `p_tile` | 提供各通道量化乘数。 |
| `o_quant_req_right` | 输出 | 6 位 × `p_tile` | 提供各通道量化右移量。 |
| `o_weight_read_en` | 输出 | 1 | 使能共享权重读取。 |
| `o_weight_read_addr` | 输出 | `p_shared_storage_addr_width` | 提供共享权重读取地址。 |
| `i_weight_read_valid` | 输入 | 1 | 指示共享权重返回有效。 |
| `i_weight_read_data` | 输入 | 128 | 提供共享权重返回数据。 |
| `o_weight_write_en` | 输出 | 1 | 使能共享权重写入。 |
| `o_weight_write_addr` | 输出 | `p_shared_storage_addr_width` | 提供共享权重写入地址。 |
| `o_weight_write_data` | 输出 | 128 | 提供共享权重写入数据。 |
| `o_weight_write_mask` | 输出 | 16 | 指定共享权重逐字节写使能。 |
| `i_storage_error` | 输入 | 1 | 报告共享操作数存储错误。 |
| `i_rd_data` | 输入 | 有符号 16 位 × `p_bus_width/8` | 提供 DMA 格式化返回数据。 |
| `i_rd_valid` | 输入 | 1 位 × `p_bus_width/8` | 指示 DMA 返回各通道有效。 |
| `i_rd_col_base` | 输入 | `$clog2(p_dma_size)` | 提供 DMA 返回的起始列索引。 |
| `i_rd_raw_data` | 输入 | `p_bus_width` | 提供 DMA 原始总线数据。 |
| `i_rd_raw_valid` | 输入 | 1 | 指示 DMA 原始数据有效。 |
| `i_read_done_q` | 输入 | 1 | 提供已保存的 DMA 读取完成状态。 |
| `i_state` | 输入 | 6 | 提供向量控制器状态。 |
| `i_state_failed` | 输入 | 1 | 指示控制器正在处理错误。 |
| `i_state_compute_commit` | 输入 | 1 | 指示当前计算结果提交阶段。 |
| `i_state_weight_read_phase` | 输入 | 1 | 允许准备权重读取。 |
| `i_state_weight_zero_address` | 输入 | 1 | 选择读取卷积核首位置权重。 |
| `i_state_output_init` | 输入 | 1 | 指示当前输出分块初始化。 |
| `i_state_vector_init` | 输入 | 1 | 指示当前向量分块初始化。 |
| `i_load_kind` | 输入 | 3 | 指定 DMA 加载数据类型。 |
| `i_c` | 输入 | `$bits(vector_engine_cfg_t)` | 提供已保存的任务配置。 |
| `i_spatial` | 输入 | 1 | 指示深度卷积或空间池化任务。 |
| `i_depthwise` | 输入 | 1 | 指示八位深度卷积任务。 |
| `i_add_s8` | 输入 | 1 | 指示量化八位向量加法任务。 |
| `i_softmax_s8` | 输入 | 1 | 指示八位 Softmax 任务。 |
| `i_max_pool` | 输入 | 1 | 指示最大值池化任务。 |
| `i_min_pool` | 输入 | 1 | 指示最小值池化任务。 |
| `i_vector_max` | 输入 | 1 | 指示向量最大值计算任务。 |
| `i_vector_min` | 输入 | 1 | 指示向量最小值计算任务。 |
| `i_vector_hadamard` | 输入 | 1 | 指示向量逐元素乘法任务。 |
| `i_active` | 输入 | `p_active_count_w` | 提供当前分块有效元素数。 |
| `i_active_lane_mask` | 输入 | `p_tile` | 指示当前分块各通道是否有效。 |
| `i_taps` | 输入 | `p_tap_count_w` | 提供卷积核或池化窗口位置总数。 |
| `i_tap` | 输入 | `p_tap_count_w` | 指定当前计算的核位置。 |
| `i_load_tap` | 输入 | `p_tap_count_w` | 指定 DMA 权重加载的核位置。 |
| `i_compute_index` | 输入 | `p_tile_index_w` | 指定计算组的首元素索引。 |
| `i_compute_group_last_q` | 输入 | 1 | 指示已保存的计算组末项条件。 |
| `o_input_buf` | 输出 | 有符号 16 位 × `p_dma_size` | 提供按元素索引访问的输入缓存。 |
| `o_rhs_buf` | 输出 | 有符号 16 位 × `p_tile` | 提供第二路向量输入。 |
| `o_input_softmax_data` | 输出 | 8 | 提供 Softmax 所选输入字节。 |
| `o_add_input_saved` | 输出 | 8 | 提供已保存的量化加法输入。 |
| `o_weight_row_last_fire` | 输出 | 1 | 指示权重返回结束当前核位置。 |
| `o_weight_data_ready` | 输出 | 1 | 指示当前核位置权重可用。 |
| `o_shared_weight_write_pending` | 输出 | 1 | 指示共享权重写入尚待完成。 |
| `o_weight_tap_nxt` | 输出 | `p_tap_count_w` | 提供当前核位置加一。 |
| `o_weight_tap_after_next` | 输出 | `p_tap_count_w` | 提供当前核位置加二。 |
| `i_weight_prefetch_q` | 输入 | `p_tap_count_w` | 提供保存的下一权重预取位置。 |
| `o_tap_last_wide` | 输出 | 1 | 指示扩展位宽比较得到核末项。 |
| `i_tap_last_modulo` | 输入 | 1 | 提供随核位置保存的末项标志。 |
| `o_tap_last_config` | 输出 | 1 | 提供新配置核元素数的末项条件。 |
| `o_tap_last_zero` | 输出 | 1 | 指示核位置归零后即为末项。 |
| `o_tap_last_increment` | 输出 | 1 | 指示核位置递增后成为末项。 |
| `o_acc_buf` | 输出 | 有符号 32 位 × `p_tile` | 提供各通道累加结果。 |
| `i_result_write_enable` | 输入 | `p_tile` | 分别使能各通道结果字节写入。 |
| `i_result_write_data` | 输入 | 8 位 × `p_tile` | 提供各通道结果字节。 |
| `i_pe_result` | 输入 | 有符号 32 位 × `p_pe_count` | 提供并行 PE 计算结果。 |
| `i_global_pool` | 输入 | 1 | 指示池化窗口覆盖完整输入图像。 |
| `i_kernel_count` | 输入 | 64 | 提供检查后的核或窗口位置数。 |
| `i_q_issue` | 输入 | `p_tile_index_w` | 指定当前量化流水通道。 |
| `i_dw_commit_vld` | 输入 | 1 | 指示深度卷积结果可提交。 |
| `i_dw_tap_advance` | 输入 | 1 | 指示深度卷积推进核位置。 |
| `i_dw_commit_index` | 输入 | `p_tile_index_w` | 指定深度卷积提交结果首通道。 |
| `i_dw_snapshot_fire` | 输入 | 1 | 指示保存完整深度卷积累加快照。 |
| `i_writeback_busy` | 输入 | 1 | 指示结果写回仍在进行。 |
| `i_input_read_base` | 输入 | `p_input_index_w` | 指定计算读取槽的起始元素索引。 |
| `i_input_response_base` | 输入 | `p_input_index_w` | 指定响应槽的起始元素索引。 |
| `i_window_response_fire` | 输入 | 1 | 指示本拍接收窗口响应。 |
| `o_window_write_pending` | 输出 | 1 | 指示已接收窗口数据尚待写入。 |
| `i_soft_input_index` | 输入 | `$clog2(p_tile)` | 选择 Softmax 输入元素。 |
| `i_pool_received` | 输入 | `p_input_index_w+1` | 提供池化批次已接收元素数。 |
| `i_pool_elements` | 输入 | `p_input_index_w+1` | 提供池化批次所需元素总数。 |
| `i_pool_input_index` | 输入 | `p_input_index_w+1` | 指定池化计算在输入缓存中的首元素。 |
| `i_pool_response_fire` | 输入 | 1 | 指示本拍接收池化输入数据。 |
| `i_pool_beat_count` | 输入 | `p_bus_shift+1` | 提供本拍池化返回的有效元素数。 |
| `o_input_lane` | 输出 | 有符号 16 位 × `p_pe_count` | 提供当前计算组输入操作数。 |
| `o_rhs_lane` | 输出 | 有符号 16 位 × `p_pe_count` | 提供当前计算组第二路操作数。 |
| `o_weight_lane` | 输出 | 有符号 8 位 × `p_pe_count` | 提供当前计算组权重。 |
| `o_accum_lane` | 输出 | 有符号 32 位 × `p_pe_count` | 提供当前计算组累加初值。 |
| `o_params_o_multiplier` | 输出 | 有符号 32 位 | 提供串行量化当前通道乘数。 |
| `o_params_o_right_shift` | 输出 | 6 | 提供串行量化当前通道右移量。 |

共享权重读取地址随请求在上升沿保存，返回的标签匹配当前核位置时可直接使用，并在下一边沿保存数据供后续计算组使用。私有权重存储同步读取；输入及量化参数的存储方式由参数和使用场景决定。`TILE_INIT` 初始化偏置，深度卷积输出初始化和快照时以偏置初始化累加值，池化和向量极值运算使用各自的极值初值。返回结果使用 `i_result_write_enable` 指定的上升沿写入相应累加项的低字节。

## 操作数存储辅助模块

### `vector_weight_bank`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 提供权重写入时钟。 |
| `write_enable` | 输入 | 1 | 允许写入权重。 |
| `write_address` | 输入 | 32 | 指定写入的卷积核位置。 |
| `read_address` | 输入 | 32 | 指定读取的卷积核位置。 |
| `write_data` | 输入 | 有符号 8 位 | 提供写入权重。 |
| `read_data` | 输出 | 有符号 8 位 | 输出所选权重，越界时为零。 |

`clk` 为时钟，`write_enable`、`write_address` 和有符号八位 `write_data` 为写接口，`read_address` 和有符号八位 `read_data` 为读接口。有效写地址小于 `DEPTH` 时在上升沿写入；读取为异步组合读取，地址越界返回零。`ADDRESS_BITS` 控制数组地址位宽；模块没有复位或握手接口。

### `vector_weight_store`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 提供存储读写时钟。 |
| `i_wr_en` | 输入 | 1 | 允许写入权重行。 |
| `i_wr_tap` | 输入 | 32 | 指定待写入核位置。 |
| `i_wr_mask` | 输入 | `p_channels` | 分别使能各通道权重写入。 |
| `i_wr_data` | 输入 | `8*p_channels` | 提供各通道的八位权重。 |
| `i_rd_tap` | 输入 | 32 | 指定同步读取的核位置。 |
| `o_rd_data` | 输出 | `8*p_channels` | 返回所选核位置的全部通道权重。 |

`clk` 为时钟；`i_wr_en`、`i_wr_tap`、`i_wr_mask`、`i_wr_data` 分别为写入使能、核位置、逐通道字节掩码及通道数据；`i_rd_tap` 和 `o_rd_data` 为读地址与结果。上升沿同步读取完整权重行，读取索引越界时返回零；只有写索引小于 `p_depth` 时允许写入。`p_channels`、`p_depth`、`p_address_width` 分别决定通道数、深度和存储地址宽度。模块没有握手或复位接口。

![私有权重存储同步读取示例](../figures/conv-vector/timing/weight-read.png)

示例中的地址 A、B 均在范围内，存储项已写入，且读取期间没有同时写入。地址在上升沿采样，对应权重行在该边沿后输出；此接口没有读使能或反压。图源及输出：[JSON5](../figures/conv-vector/timing/weight-read.json5)、[SVG](../figures/conv-vector/timing/weight-read.svg)、[HTML](../figures/conv-vector/timing/weight-read.html)。

### `vector_window_bank_map`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_base` | 输入 | 3 | 提供输入存储起点的分区编号。 |
| `i_column` | 输入 | 3 | 提供本拍返回列号的低三位。 |
| `o_first` | 输出 | 3 | 输出首项写入的分区编号。 |
| `o_source` | 输出 | 3 位 × 8 | 为每个目标分区选择来源通道。 |

`i_base[2:0]` 为输入存储起点分区，`i_column[2:0]` 为返回列号的低三位。组合输出 `o_first = (i_base + i_column) mod 8`，各目标分区 `b` 的来源通道为 `o_source[b] = (b - o_first) mod 8`。

### `vector_window_valid_mux`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_values` | 输入 | 4 | 提供当前半组的通道有效位。 |
| `i_index` | 输入 | 2 | 选择半组内的通道编号。 |
| `o_value` | 输出 | 1 | 输出所选通道的有效位。 |

`i_values[3:0]` 为四个通道的有效位，`i_index[1:0]` 为索引，组合输出 `o_value = i_values[i_index]`。

### `vector_quant_params`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 提供参数写入时钟。 |
| `i_wr_en` | 输入 | 1 | 允许接收参数总线数据。 |
| `i_wr_multiplier` | 输入 | 1 | 选择更新量化乘数。 |
| `i_wr_shift` | 输入 | 1 | 选择更新量化移位量。 |
| `i_wr_byte_index` | 输入 | `p_dma_index_width` | 指定参数数组的起始字节索引。 |
| `i_wr_data` | 输入 | `p_bus_width` | 提供连续参数数据。 |
| `i_active` | 输入 | `p_active_width` | 指定当前有效参数项数。 |
| `i_rd_index` | 输入 | `p_read_index_width` | 选择串行读取通道。 |
| `o_multiplier` | 输出 | 有符号 32 位 | 输出所选通道乘数。 |
| `o_right_shift` | 输出 | 6 | 输出所选通道右移量。 |
| `o_multiplier_vec` | 输出 | 有符号 32 位 × `p_entries` | 输出各通道并行乘数。 |
| `o_right_shift_vec` | 输出 | 6 位 × `p_entries` | 输出各通道并行右移量。 |

`clk` 为时钟，`i_wr_en` 允许参数写入，`i_wr_multiplier` 和 `i_wr_shift` 选择更新乘数或移位字段；`i_wr_byte_index` 为写入起始字节索引，`i_wr_data` 为连续参数数据，`i_active` 为当前有效参数项数。写入在上升沿发生，超出 `p_entries` 或 `i_active` 的项被忽略；移位字段保存六位的 `31 - i_wr_data[5:0]`，每个总线字分别计算。`i_rd_index` 选择异步读取项，`o_multiplier` 和 `o_right_shift` 返回该项，越界读取返回零。`o_multiplier_vec`、`o_right_shift_vec` 为并行输出；`p_parallel_output=0` 时这些并行输出为零。`p_entries`、`p_bus_width` 及三个索引宽度参数决定存储和接口尺寸。模块无复位和握手接口。
