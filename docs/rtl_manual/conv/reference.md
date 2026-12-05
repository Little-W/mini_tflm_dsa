# 卷积与向量处理 RTL 详细说明

NHWC 表示按批次、高度、宽度、通道排列张量数据；INT8 表示 8 位有符号整数。Q31 表示使用 31 个小数位的定点格式。限幅表示将结果限制在配置的最小值和最大值之间，超出范围的值取相应边界值。

## 目录范围

`rtl/npu/conv` 包含虚拟矩阵分块路径、隐式 im2col 前端、AXI 读取保护和仲裁、向量处理引擎及其辅助模块。本文按模块说明接口和行为，信号宽度以源文件参数和声明为准。模块间的连接以实际例化为准。

流式路径及辅助模块参见 [conv-stream.md](../conv-stream.md)，请求路径参见 [conv-request.md](../conv-request.md)，向量引擎及辅助模块参见 [conv-vector.md](../conv-vector.md)。

各模块的逐信号接口表见[模块文档索引](index.md)，包含端口方向、位宽、数组维度及作用说明。

包含子实例的模块参见[实例层次图目录](../figures/conv/hierarchy/index.md)。图中外框表示模块归属，内部方框表示源码中的实例声明；生成条件和循环以 RTL 为准。

## 虚拟矩阵分块路径

![虚拟矩阵分块路径](../figures/conv/tile-path.png)

图源：[tile-path.drawio](../figures/conv/tile-path.drawio)。

### `conv_ia_tile_path`

该模块将虚拟的有符号 16 位展开矩阵地址转换为输出位置 `p0` 和累加位置 `q0`，经 `u_front` 读取实际 NHWC 输入张量，再由 `u_write` 转换为输入加载器写入格式。虚拟矩阵不需要分配实际存储。

[逐信号接口表](conv_ia_tile_path.md#逐信号接口)。

`init_cfg && cfg_ready` 时保存虚拟基地址和步长；步长为零或奇数时设置错误。`tl_start && !tl_busy` 时接收分块，检查地址和行数后进入 `DIV_START`、`DIV_WAIT`，逐周期累加步长求得行号；剩余字节偏移右移一位得到 `q0`。`ISSUE` 状态等待前端的 `tile_ready`，`WAIT_TILE` 等待 `fe_done`。错误进入 `FAULT`，可通过新的有效配置重新初始化。

### `conv_ia_write_adapter`

组合适配器将前端两路有符号 16 位数据送至四路 `tl_wr_data` 的前两路，其他两路填零。`in_ready = selected`；仅当 `selected && in_valid && in_mask[i]` 时，对应的前两路 `tl_wr_valid[i]` 有效。槽号、行号和列号直接传递，`tl_wr_use_16bits` 恒为 1。该模块没有时钟和内部寄存器。

## 隐式 im2col 前端

配置接收、取数选择、缓存请求与输出推进的流程图见[前端模块说明](conv_im2col_frontend.md#功能与时序)。

### `conv_im2col_frontend`

前端接收卷积配置与分块描述符，计算窗口的输入位置，通过缓存读取张量数据，并输出校正后的有符号 16 位数据。直接例化包括 `u_geometry`、`u_descriptor`、`u_stream`、`u_prefetch`、`u_request_pipeline` 和 `u_cache`；其中 `u_cache` 为 `conv_read_cache`，其实现位于本目录以外。

[逐信号接口表](conv_im2col_frontend.md#逐信号接口)。

配置在 `cfg_valid && cfg_ready` 时接收，分块在 `tile_valid && tile_ready` 时接收，输出在 `wr_valid && wr_ready` 时传输。`REGISTER_DESCRIPTOR`、`REGISTER_ROW_ADDRESS` 和 `REGISTER_CACHE_REQUEST` 决定相应寄存边界；缓存响应深度由 `CACHE_RESPONSE_DEPTH` 指定，因此不同参数设置的周期数应依对应配置分析。

### `conv_im2col_geometry`

![卷积几何模块的坐标和地址计算](../figures/conv/im2col-geometry.png)

图中展示坐标候选和通道地址两条计算路径。图源：[im2col-geometry.drawio](../figures/conv/im2col-geometry.drawio)。

该模块检查卷积配置，并准备坐标、通道范围、窗口回收和缓存索引。`i_cfg_valid`、`i_cfg_ready` 与 `i_cfg` 提供配置接收条件和配置内容；`i_p0`、`i_q0`、当前输出和卷积核坐标及地址上下文用于计算当前与候选位置。`o_cfg_ok`、`o_cfg_input_bytes`、`o_cfg_red` 和 `o_cfg_positions` 给出配置检查及几何结果；`o_channel_addr`、`o_p_fast_valid`、`o_p_fast_x`、`o_p_fast_y` 和 `o_request_retire` 提供运行地址、快速解码与回收信息。`i_clk`、`i_rst_n` 控制内部寄存器；配置准备阶段由 `o_cfg_prepare_phase` 指示。

[逐信号接口表](conv_im2col_geometry.md#逐信号接口)。

`i_state` 指定当前运行状态；在 `ADDRESS_BASE` 状态的上升沿，通道索引按 `i_c.input_s16` 转成字节偏移并保存，随后与组基地址相加。配置准备的地址步长阶段为 3 时，模块在上升沿保存范围端点和跨段标志，供后续候选坐标范围检查使用。

### `conv_im2col_descriptor`

![提交描述符的字段选择](../figures/conv/descriptor-selection-flow.png)

`p_register_descriptor` 使能时，提交处理使用保存的描述符；关闭时使用当前准备结果。图源：[descriptor-selection-flow.drawio](../figures/conv/descriptor-selection-flow.drawio)。

模块准备输入分块描述符、复用窗口上下文并保存提交数据。输入包括 `i_tile_valid`、`i_tile_ready`、`i_tile_p0`、`i_tile_q0`、行列数及槽号，另接收几何、缓存字和当前状态上下文；`o_tile_prepared_valid` 指示准备项有效，`o_tile_commit` 指示提交，`o_committing_tile_packed` 提供打包的描述符。`i_commit_request` 表示允许提交准备项，`p_register_descriptor` 决定描述符是否经过寄存路径。模块由 `i_clk` 工作，`i_rst_n` 异步低有效复位。

[逐信号接口表](conv_im2col_descriptor.md#逐信号接口)。

`i_tile_valid && i_tile_ready` 形成接收事件。直接模式下，该事件同时产生 `o_tile_commit`；寄存模式下，根据 `p_parallel_commit` 选择外部提供的提交允许信号，或等待准备项有效、错误未置位且前端空闲或当前分块结束。`u_addresses` 计算候选地址和数据字匹配，`u_prepared_address` 形成准备首地址，`u_commit` 计算提交描述符；`u_word_status` 在有效快速描述符提交时保存数据字命中和填充状态。

#### 描述符与几何路径中的辅助模块

| 模块 | 输入、输出与行为 | 时序 |
|---|---|---|
| `conv_descriptor_bounds` | 检查描述符空间行、累加起点和通道组列范围。 | 组合逻辑。 |
| `conv_descriptor_extent` | 根据 `i_tile_p0`、`i_tile_rows`、`i_position_count` 检查空间范围，根据 `i_tile_q0` 和 `i_reduction_len` 产生 `o_tile_q_before_end`。 | 组合逻辑。 |
| `conv_descriptor_prepared_address` | 根据 `i_operation` 和核位置步长形成参考地址；输入确定时输出 `i_candidate`，输入含未知值时使用参考运算结果。 | 组合逻辑。 |
| `conv_descriptor_padding_select` | 根据窗口上下文、位置匹配、下一分块、跳核和回绕条件，从 `i_padding` 选择 `o_padding`。 | 组合逻辑。 |
| `conv_descriptor_word_status` | 比较目标标签与保存字、运行字和当前响应标签，输出保存字命中、运行字命中与填充状态；当前响应有效时优先用于运行字比较。 | `i_write` 有效的 `i_clk` 上升沿保存输出。 |
| `conv_coordinate_step` | 对 `i_base` 加上 `i_delta`，输出定宽 `o_sum`，并检查步进后的坐标是否位于 `[0, i_limit)`。 | 组合逻辑。 |
| `conv_full_address_add` | 将 `i_a` 与 `i_b` 相加，输出 32 位模加法结果 `o_sum`。 | 组合逻辑。 |
| `conv_group_base_address` | 将输入基址、像素通道乘积和组内元素偏移按 `i_input_s16` 转换为字节地址并相加，输出 32 位组基址。 | 组合逻辑。 |
| `conv_word_address_match` | 分别计算正常步进和回绕步进后的字地址，依据 `i_wrap` 选择结果并与 `i_target` 比较，输出 `o_equal`。 | 组合逻辑。 |

#### 描述符接收模块

![描述符接收许可的主要计算路径](../figures/conv/descriptor-admission.png)

图源：[descriptor-admission.drawio](../figures/conv/descriptor-admission.drawio)。

以下位宽中的参数以各模块声明为准；单独列出的控制位均为一位。

| 模块 | 功能和接口 | 时序 |
|---|---|---|
| `conv_im2col_admission` | 根据 3 位 `i_config_phase`、2 位 `i_address_phase`、5 位 `i_pending`、4 位 `i_current`、3 位 `i_word_source` 及配置、输出和响应条件，计算 `o_admission_ready`、`o_ready_context`、`o_ready`、`o_commit`。内部例化 `u_static_ready`、`u_phase_context` 和 `u_admission`。 | 组合；`p_register_descriptor` 改变运行接收策略。 |
| `conv_descriptor_static_ready` | 配置阶段和地址阶段均为零、`i_configured` 有效且 `i_error` 与 5 位 `i_pending` 全零时输出 `o_ready`。 | 组合。 |
| `conv_descriptor_phase_context` | 用 4 位 `i_current`、3 位 `i_word_source` 和检查、等待、写就绪、末行条件生成 3 位 `o_base`、`o_commit`、`o_unready_base`、`o_unready_commit` 及 `o_early`。 | 组合。 |
| `conv_descriptor_run_admission` | 合并静态许可、空闲或末次输出条件以及缓存成功、失败和快速复用条件，产生 `o_ready` 和 `o_commit`；例化 `u_ordinary`、`u_prepared`。 | 组合；`p_register_descriptor` 控制准备槽策略。 |
| `conv_descriptor_output_accept` | `o_accept = i_enabled && (i_idle || (i_write_ready && i_chunk_end && i_output))`。 | 组合。 |
| `conv_im2col_descriptor_state` | 根据 `i_invalid`、`i_fast`、`i_padding`、`i_word_hit`、`i_cache_req_ready` 选择枚举 `o_state`；快速路径可选择检查、零填充、数据流、等待字或发起读取状态。 | 组合；`p_register_descriptor` 影响状态选择。 |

`conv_im2col_admission` 的[逐信号接口表](conv_im2col_admission.md#逐信号接口)列出了所有输入和输出。

#### 描述符地址与提交模块

![描述符首字状态中的范围和标签比较](../figures/conv/descriptor-read-state.png)

图源：[descriptor-read-state.drawio](../figures/conv/descriptor-read-state.drawio)。

| 模块 | 功能和接口 | 时序 |
|---|---|---|
| `conv_descriptor_addresses` | 以 32 位行、窗口和数据字地址及步长计算 `o_candidate_address[6:0][1:0][31:0]`，并给出 10 组各 2 位的 `o_word_candidates` 与若干命中标志；`p_word_shift` 决定字标签低位截取。 | 组合；候选计算由参数选择。 |
| `conv_descriptor_read_state` | 保存 32 位 `i_incoming_address` 的字标签、由 32 位 `i_columns` 计算的字节数，以及是否为单行、是否使用窄通道和是否命中的检查结果；输出 `[31:p_word_shift]` 的 `o_prepared_tag`、准备与运行项的等待读取标志、是否可以在一个数据字内完成的标志，以及取消请求信号。 | `i_accept` 保存地址上下文；`i_commit` 转移等待读取状态，`i_response_consumed` 清除运行等待；`i_configure` 或 `i_error` 清除等待状态，`i_rst_n` 异步复位。 |
| `conv_descriptor_word_span` | 输入 `i_offset[p_word_shift-1:0]` 和 32 位 `i_bytes`，检查定宽和是否不超过读取字节数 `1 << p_word_shift`，输出 `o_inside`。当 `0 < p_word_shift < 32` 时，任一输入含 X 或 Z 均输出 X；其他参数分支直接使用 32 位加法和比较。 | 组合。 |
| `conv_descriptor_commit` | 接收两份 `p_prepared_tile_width` 位打包描述符、卷积配置、33 位或 `p_coord_w` 位坐标位移和 32 位步长，输出同宽 `o_committing_tile_packed` 及 2 位 `o_coordinate_valid`。 | 组合；按参数选择准备描述符或当前描述符及地址计算。 |
| `conv_descriptor_add` | `i_a`、`i_b` 和 `o_sum` 均为 `p_width` 位，`i_carry` 为输入进位，输出定宽模加结果。 | 组合。 |
| `conv_descriptor_address_add` | 以 `p_width` 位 `i_a`、`i_b` 和 `i_carry` 计算 `p_width` 位地址 `o_sum`。 | 组合。 |
| `conv_kernel_step_equal` | 将 16 位 `i_base` 加上 3 位有符号 `i_step`，与 16 位 `i_last` 比较，输出 `o_equal`。 | 组合，比较采用 16 位模加结果。 |
| `conv_descriptor_group_steps` | 输入 32 位 `i_reduction` 和 16 位 `i_group_channels`，分别输出增加一组和两组后的 33 位 `o_next_group`、`o_skip_group`。 | 组合。 |

#### 描述符范围模块

| 模块 | 功能和接口 | 时序 |
|---|---|---|
| `conv_descriptor_row_range_result` | 合并 `i_high_before`、`i_high_equal`、`i_high_last`、`i_low_carry`、`i_low_within`，输出描述符全部行是否在范围内的 `o_within`。 | 组合。 |
| `conv_descriptor_group_fits` | 输入 16 位 `i_channel`、`i_group`、`p_low_width` 位 `i_columns` 和 3 位 `i_high_relation`，输出列范围是否适合通道组的 `o_fits`。 | 组合；`p_saved_high` 控制是否使用保存的高位关系。 |
| `conv_descriptor_position` | 输入 32 位提交位置与目标位置、`p_count_width` 位行数及配置、提交、无效条件；输出 `o_equal`。 | 复位清零保存终点；有效提交在上升沿保存提交位置加行数，配置接收优先且保持终点；目标比较为组合。 |
| `conv_descriptor_window_target` | 输入 32 位待准备和已保存的累加起点、33 位 `i_step`、32 位 `i_target`，输出完整目标比较结果 `o_equal`。 | `i_write` 有效时在 `i_clk` 上升沿保存 33 位准备目标，其后组合比较。 |
| `conv_descriptor_qualify` | 将 `p_flags` 位 `i_flags` 与 `p_expected` 比较，结合 2 位 `i_window` 和 `p_window_priority` 产生 `o_valid`。 | 组合。 |

#### 几何与范围辅助模块

![回绕状态逐位更新](../figures/conv/wrap-update-flow.png)

图源：[wrap-update-flow.drawio](../figures/conv/wrap-update-flow.drawio)。

![通道索引的低位与高位计算](../figures/conv/channel-sum-flow.png)

图源：[channel-sum-flow.drawio](../figures/conv/channel-sum-flow.drawio)。

| 模块 | 功能和接口 | 时序 |
|---|---|---|
| `conv_history_row_increment` | 对 16 位 `i_row` 加一，输出 17 位 `o_row` 及最高进位 `o_carry`。 | 组合。 |
| `conv_history_wrap_select` | 组合 `i_width_nonzero`、末列与回绕目标比较、位置先后关系，输出 `o_wrap`。 | 组合。 |
| `conv_im2col_wrap_state` | 从 6 位 `i_row_candidate`、9 位 `i_tap_candidate` 及配置、描述符、流状态生成 3 位 `o_wrap`；内部 `u_wrap_update` 选择写入和值。 | `rst_n` 异步复位；配置、提交或流推进等条件决定各位在 `clk` 上升沿更新。 |
| `conv_im2col_wrap_update_select` | 在 4 组各 6 位 `i_candidate` 中依次处理配置、提交、描述符检查、错误、流接收及解码候选，输出 3 位 `o_write` 和 `o_value`。 | 组合，按源码 `case` 顺序选择。 |
| `conv_output_width_nonzero` | 检查 16 位 `i_width` 是否非零，输出 `o_nonzero`。 | 组合。 |
| `conv_coordinate_range` | 输入 `p_width` 位 `i_base`、`i_lower`、`i_upper` 与 `i_block_cross`，输出坐标是否位于下界包含、上界不包含的模区间 `o_valid`。 | 组合；内部 `u_result` 合并上下界条件。 |
| `conv_coordinate_range_result` | 输入上下界高段匹配、低段先后关系和 `i_block_cross`，输出合并范围标志 `o_valid`。 | 组合。 |
| `conv_stream_epoch_sum` | 输入 16 位组偏移、18 位通道和 `p_lanes+1` 位步长选择，输出 18 位组偏移、通道与选中步长的和值 `o_sum`。 | 组合，内部并行计算低段进位和高段候选。 |
| `conv_stream_epoch_carry_bit` | 对 `p_width` 位 `i_low` 结合参数 `p_step`、`p_carry` 判断指定进位区间，输出 `o_selected`。 | 组合。 |
| `conv_stream_epoch_increment` | 对 `p_width` 位 `i_value` 按参数 `p_increment` 加一或加二，输出同宽 `o_value`。 | 组合。 |
| `conv_stream_epoch_low_carry` | 输入 `p_width` 位 `i_a`、`i_b`，输出两数相加的最高进位 `o_carry`。 | 组合。 |

### `conv_im2col_stream`

模块负责流式输出的通道范围、地址推进和写入数据选择。`i_word_buf`、`i_word_addr`、`i_word_valid` 及缓存响应输入提供数据来源；当前分块的通道、列、填充与运行状态共同决定 `o_wr_data`、`o_wr_mask`、缓存请求及推进条件。`i_wr_valid && i_wr_ready` 表示输出被接收，`i_wr_last` 表示当前输出结束分块；请求寄存和描述符寄存相关参数影响内部处理边界。

## AXI 读取模块

### `conv_axi_span_reader`

模块读取从 `req_addr` 开始、长度为 `req_bytes` 的精确字节区间。`req_valid && req_ready` 接收请求；`rsp_valid && rsp_ready` 接收一个结果，`rsp_word_addr`、`rsp_data`、`rsp_strb` 描述对应总线字及有效字节，`rsp_last` 表示该区间的最后一拍。非对齐前缀和后缀采用单字节读取，对齐的中间部分采用递增突发，并限制突发长度和 4 KiB 页边界。`rsp_error` 反映 `rresp` 错误或 `rlast` 与预期拍数不一致。模块同时只处理一个在途突发；最后一拍被接收时可以接收下一请求。

### `conv_axi_read_mux`

模块在启用时仲裁 A 路 DMA 与 B 路输入缓存的 AXI 突发，记录响应所属端，直到最后一拍被接收。地址等待期间保存已选端；在途突发结束的同一周期可以接收新地址。两路同时请求时由 `prefer_b` 选择，并在成功接收地址后改变偏好。`enable=0` 时 A 路直通；`idle` 表示内部没有在途突发或等待接收的已选地址。

### `conv_axi_read_guard`

模块在 `cfg_valid` 时保存四组 `cfg_base` 与 `cfg_end`，其中结束地址为不包含在范围内的右端点。启用时限制外部读取范围，对边界处无效字节补零；满足条件的请求可保持突发形式，边界请求使用较小传输。上游和外部 AXI 信号逐项列于[接口表](conv_axi_read_guard.md#逐信号接口)；`o_arb_arvalid` 指示提交给仲裁器的地址请求有效，`idle` 表示保护逻辑及已接收事务均空闲。`SPLIT_GEMM_4K` 控制非卷积模式下的页边界处理。

## 向量处理

### `vector_engine`

向量引擎连接任务控制、地址计算、操作数存储、运算和结果写回，支持向量求和与极值计算、逐元素运算、量化加法、深度卷积、池化和 Softmax。主要实例包括 `u_control`、`u_address`、`u_operand_store`、`u_config_check`、`u_writeback`、生成数组中的 `u_pe`、`u_reduce_alu`、`u_scalar_multiplier`、`u_softmax`、`u_rounding` 和 `u_activation`。

[逐信号接口表](vector_engine.md#逐信号接口)。

任务完成信息使用 `done_valid && done_ready` 握手；结果数据使用 `src_wvalid && src_wready` 握手。窗口请求和响应分别使用各自的 `valid/ready` 对。任务完成前接收已经发出的存储响应。

### `vector_pe`

`i_en` 有效的时钟上升沿保存 `i_op`、`i_a`、`i_b`、`i_acc` 及结果选择条件，随后由组合逻辑输出 `o_result`；暂停时操作数保持。操作码 0 为乘加，1 为求和，2、3 为极值选择，4 为有符号乘法，5、6 在 `ENABLE_EXTENDED_MULTIPLY` 打开时分别为无符号和混合符号乘法。输出保留 32 位。模块无复位端口和有效位输出。

### `vector_reduce_alu`

对有符号 32 位 `i_lhs` 和 `i_rhs` 执行组合加法或极值选择。`i_max` 选择较大值，`i_min` 选择较小值，同时有效时 `i_min` 优先；加法保留低 32 位。`clk` 为保留接口，计算本身为组合逻辑。

### `vector_round_shift`

对 64 位有符号 `value` 按 `amount` 算术右移并按最近偶数规则舍入，输出 `result` 和向下取整结果 `floor_value`。`REGISTER_INPUT` 和 `REGISTER_MIDDLE` 分别决定输入与中间结果是否在时钟上升沿寄存；两者均关闭时为组合路径。该模块没有握手信号，调用方需按参数配置管理数据有效时序。

### `vector_config_check`

模块分阶段检查 `cfg` 的字段、运算尺寸及地址范围。`start` 启动检查，`ready` 表示可接收请求，`done` 表示检查完成，`error` 表示检查失败；调用方在 `done` 有效之前保持 `cfg` 稳定。`i_input_range` 选择输入张量读取方式对应的受检范围；`kernel_count`、`position_count`、`input_bytes`、`output_bytes`、`weight_bytes` 返回计算结果，`o_read_end[4]` 给出四个读取区间不包含的右端点。时序状态包括 `CALCULATE`、`CAPTURE`、`FIELDS`、范围选择与比较，以及 `COMPLETE`。

### `vector_softmax`

模块以预先生成的 Q31 指数表计算 INT8 Softmax，并采用最近偶数舍入。`start` 提交长度为 `depth` 的任务，`ready` 表示可接收任务，`done` 表示全部输出已经生成，`error` 表示长度或查表读取错误。模块通过 `input_index` 和 `input_data` 读取输入，以 `lut_req_valid && lut_req_ready` 发出查表请求，通过 `lut_rsp_valid` 接收结果。`exp_we`、`exp_index`、`exp_wdata` 和 `exp_rdata` 连接外部指数值存储；`out_we`、`out_index`、`out_data` 写出归一化结果；`mul_a`、`mul_b` 和 `mul_product` 连接共享乘法器。`MULTIPLIER_LATENCY` 与 `INPUT_REGISTERED` 配置外部数据路径的时序。

### `vector_softmax_accumulator`

模块累计 20 位指数近似值。`i_vld` 标识输入 `i_value` 和 `i_increment` 有效，输入在当前上升沿保存，并在下一上升沿加到 32 位 `o_sum`；可连续接收有效数据。`i_clear` 在时钟上升沿清除累计值及待处理标志；`rst_n` 拉低时异步清除待处理标志，在 `rst_n` 保持低电平期间的时钟上升沿清除累计值。

### `registered_multiplier_s32` 和 `vector_scalar_multiplier`

`registered_multiplier_s32` 接收 `i_a` 和 `i_b` 两个 32 位有符号输入，输出 64 位 `o_product`。使能 `i_en` 共同推进可选输入寄存器、部分积寄存器和乘积寄存器，关闭使能时保持。`p_input_register` 和 `p_b_input_register` 分别控制输入 A、B 的寄存。`vector_scalar_multiplier` 例化该模块并将 `i_en` 接为常量 1；其 `a`、`b` 与 `product` 分别连接两个输入和乘积输出，默认配置具有部分积与最终乘积两个寄存边沿。

### `vector_activation_clamp` 和 `vector_activation_stage`

两者均提供量化、量化加法、二次幂平均池化及通用平均池化四路限幅结果，依次输出到 `o_result[0]` 至 `o_result[3]`。输入包括舍入数值、平均池化结果、`cfg_output_offset`、`cfg_minimum` 和 `cfg_maximum`。`vector_activation_clamp` 在时钟上升沿保存量化路径的偏移前阈值，其余路径组合输出。`vector_activation_stage` 例化 `u_base`，并在时钟上升沿保存量化加法的偏移候选与范围配置，再组合产生加法限幅结果；其余三路来自 `u_base`。

### `vector_writeback` 和 `vector_banked_writeback`

两种写回模块均接收 `request_valid`、`request_address`、`request_bytes`、`request_byte_output`、`result_words`、`request_coalesce` 和 `request_last`；`request_valid && request_ready` 表示请求被接收。允许合并时，相邻地址的数据可保存在同一待发送事务；`flush` 促使已缓存数据发送。`wr_req`、`wr_granted` 和 `wr_start` 连接 DMA 写入仲裁，`src_wvalid && src_wready` 传输 `src_wdata` 和 `src_wmask`，`wr_done`、`wr_error` 返回事务结果。模块以 `busy`、`done`、`error` 报告状态。`vector_banked_writeback` 使用两组字节存储区，并在请求的最后一个总线字存入相应存储区时拉高 `request_ready`，请求方在此前需要保持请求内容稳定。
