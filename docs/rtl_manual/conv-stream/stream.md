# 流式传输和缓存访问

`conv_im2col_stream` 的输出传输条件为 `i_wr_valid && i_wr_ready`。在流式推进和下一行推进的读取请求中，此条件分别与预先计算的 `stream_request_eligible`、`row_request_eligible` 相与。`o_cache_rsp_ready` 在 `WAIT_WORD` 状态且 `i_wr_ready || i_cache_rsp_error` 时为 1；读取错误因此可以在下游未就绪时被接收。请求地址按卷积核位置、输入描述符、下一行、流式下一字和当前地址的顺序选择，具体选择条件见源代码。

`i_cache_req_ready` 影响推进后的状态：选定的流式读取请求，或者满足下一行读取资格的行请求，被缓存接受时将目标状态设置为 `WAIT_WORD`；尚未接受时保留 `FETCH`。在已寄存描述符路径中，地址推进使用输入 `i_stream_operation_accept` 和 `i_stream_transfer_accept`；描述符提交参与地址更新选择。`i_rst_n` 为异步低有效复位，地址和通道位置寄存器复位为零。

## 时序示例

### 输出接收与寄存器更新

![流式输出接收与寄存器更新](../figures/conv-stream/timing-stream-advance.png)

[WaveDrom 源文件](../figures/conv-stream/timing-stream-advance.json5) · [SVG](../figures/conv-stream/timing-stream-advance.svg) · [离线查看与编辑](../figures/conv-stream/timing-stream-advance.html)

示例采用 `p_register_descriptor=1`、`p_lanes=2` 和 8 位输入；当前状态为 `STREAM`，无描述符提交或通道接收，当前传输既不到行末，也不到通道组末尾，并且 `i_col_idx < i_active_cols_q`。列余量和有效列余量均为 6，通道组及缓存字范围允许本次输出两个样本。示例中的外部输入 `i_stream_operation_accept` 与 `i_stream_transfer_accept` 在本次接收周期均为 1。`i_wr_valid` 为 1 且 `i_wr_ready` 为 0 时，图示寄存器保持原值；随后在两者同时为 1 的上升沿，`o_addr` 从 `0x100` 更新为 `0x102`，`o_ch_q` 从 0 更新为 2，两个剩余计数从 6 更新为 4。

### 缓存错误响应接收

![缓存错误响应接收](../figures/conv-stream/timing-cache-response.png)

[WaveDrom 源文件](../figures/conv-stream/timing-cache-response.json5) · [SVG](../figures/conv-stream/timing-cache-response.svg) · [离线查看与编辑](../figures/conv-stream/timing-cache-response.html)

示例期间外部输入 `i_state` 保持 `WAIT_WORD`。当 `i_cache_rsp_error` 为 1 时，即使 `i_wr_ready` 为 0，`o_cache_rsp_ready` 仍为 1；`i_cache_rsp_valid` 与 `o_cache_rsp_ready` 同时为 1 的上升沿接收响应。响应后的前端状态由外部控制逻辑确定。

### `conv_im2col_stream` 参数

| 参数 | 默认值及作用 |
|---|---|
| `p_size` | 16，默认分块尺寸 |
| `p_slot_w` | 3，分块描述符槽编号宽度 |
| `p_lanes` | 2，输出样本通道数 |
| `p_line_bytes` | 16，缓存行字节数 |
| `p_bus_width` | 32，输出总线宽度 |
| `p_narrow_lanes` | `p_bus_width/8`，窄输出通道数 |
| `p_register_cache_request` | 1，选择寄存缓存请求路径 |
| `p_register_descriptor` | 1，选择寄存描述符路径 |
| `p_register_row_address` | `p_register_descriptor`，选择寄存下一行地址 |
| `p_rw` | `$clog2(p_size+1)`，输入行列计数宽度 |

其余派生宽度为 `p_lane_bytes = p_lanes <= 4 ? 4 : 1 << $clog2(p_lanes)`，`p_cache_read_bytes = min(p_lane_bytes,p_line_bytes)`，`p_cache_read_width = 8*p_cache_read_bytes`，`p_word_shift = $clog2(p_cache_read_bytes)`，`p_tile_count_w = $clog2(p_size+1)`，`p_chunk_count_w = $clog2(p_lanes+1)`；`p_saved_group_lanes = p_lanes <= 16 ? p_lane_bytes : 4`，`p_prepared_tile_width = 528+3*p_tile_count_w+p_slot_w+p_saved_group_lanes-p_word_shift`。

其他局部参数为 `p_saved_word_range = (p_lanes <= 16 && p_lanes <= p_cache_read_bytes)`，用于选择保存字内范围的实现；`p_group_low_w = (p_lanes > 1 && p_lanes <= 32768) ? $clog2(p_lanes) : 1`，`p_group_high_w = 16-p_group_low_w`，分别用于分段比较；`p_coord_w=35` 为坐标宽度；`p_contiguous_chunk = (p_lanes <= 16 && p_lanes <= (1 << p_tile_count_w))`，用于选择连续通道范围实现。

### `conv_im2col_stream` 接口

以下各项均为输入，除非表格明确标注输出；未写位宽的信号为一位。`i_cfg` 和 `i_c` 的类型为 `conv_im2col_pkg::conv_cfg_t`，`i_state` 和 `o_stream_advance_state` 的类型为 `conv_im2col_frontend_pkg::st_t`。

| 信号 | 方向 | 位宽/类型 | 作用 |
|---|---|---|---|
| `i_clk` | 输入 | 1 位 | 流式输出时钟 |
| `i_rst_n` | 输入 | 1 位 | 异步低有效复位 |
| `i_cfg_valid` | 输入 | 1 位 | 输入配置有效 |
| `i_cfg_ready` | 输入 | 1 位 | 当前周期允许接收配置 |
| `i_cfg` | 输入 | `conv_im2col_pkg::conv_cfg_t` | 输入卷积配置 |
| `i_tile_valid` | 输入 | 1 位 | 输入分块描述符有效 |
| `i_tile_ready` | 输入 | 1 位 | 当前周期允许接收分块 |
| `i_tile_admission_ready` | 输入 | 1 位 | 运行状态允许描述符提交 |
| `i_tile_rows` | 输入 | `[p_rw-1:0]` | 输入分块的有效行数 |
| `i_tile_cols` | 输入 | `[p_rw-1:0]` | 输入分块的有效列数 |
| `i_wr_valid` | 输入 | 1 位 | 输出数据有效 |
| `i_wr_ready` | 输入 | 1 位 | 下游允许接收输出 |
| `i_wr_last` | 输入 | 1 位 | 当前输出完成本分块 |
| `i_state` | 输入 | `conv_im2col_frontend_pkg::st_t` | 当前前端运行状态 |
| `i_descriptor_check` | 输入 | 1 位 | 当前运行项处于已寄存描述符的检查周期 |
| `i_descriptor_preview_safe` | 输入 | 1 位 | 提前读取不会越过待提交项的后续数据字 |
| `i_word_output_q` | 输入 | 1 位 | 当前输出使用缓存数据字 |
| `i_c` | 输入 | `conv_im2col_pkg::conv_cfg_t` | 当前保存的卷积配置 |
| `i_tile_rows_in_range` | 输入 | 1 位 | 输入分块的全部行处于空间范围内 |
| `i_tile_q_before_end` | 输入 | 1 位 | 输入归约起点小于归约长度 |
| `i_last_group_channel_q` | 输入 | `[15:0]` | 保存的通道组末位置 |
| `i_window_group_remaining_q` | 输入 | `[16:0]` | 保存窗口起点的剩余通道数 |
| `i_q0` | 输入 | `[31:0]` | 当前分块的归约起点 |
| `i_col_idx` | 输入 | `[p_tile_count_w-1:0]` | 当前输出列位置 |
| `i_cols_q` | 输入 | `[p_tile_count_w-1:0]` | 当前分块的总列数 |
| `i_active_cols_q` | 输入 | `[p_tile_count_w-1:0]` | 当前分块的有效归约列数 |
| `i_row_last_q` | 输入 | 1 位 | 当前输出处于分块末行 |
| `i_past_active_q` | 输入 | 1 位 | 当前输出已经越过有效归约范围 |
| `i_narrow_output` | 输入 | 1 位 | 输出受总线窄通道范围限制 |
| `i_ch0_q` | 输入 | `[15:0]` | 当前分块保存的组内起始通道 |
| `i_ch0` | 输入 | `[31:0]` | 当前行使用的组内起始通道 |
| `i_q_current` | 输入 | `[32:0]` | 当前输出的完整归约位置 |
| `i_channel_addr` | 输入 | `[31:0]` | 当前通道的字节地址 |
| `i_pad_q` | 输入 | 1 位 | 当前输入位置需要填充 |
| `i_word_buf` | 输入 | `[p_cache_read_width-1:0]` | 保存的缓存数据字 |
| `i_saved_word_addr` | 输入 | `[31:0]` | 运行寄存器保存的数据字地址 |
| `i_word_addr` | 输入 | `[31:0]` | 保存数据字的字节地址 |
| `i_word_valid` | 输入 | 1 位 | 保存的数据字有效 |
| `i_decode_index` | 输入 | `[31:0]` | 当前归约解码位置 |
| `i_decode_inner` | 输入 | `[31:0]` | 当前归约解码的组内通道 |
| `i_cache_req_ready` | 输入 | 1 位 | 缓存允许接收读取请求 |
| `i_cache_rsp_valid` | 输入 | 1 位 | 缓存返回的数据有效 |
| `i_cache_rsp_error` | 输入 | 1 位 | 缓存返回读取错误 |
| `i_byte_offset_sum` | 输入 | `[p_word_shift+1:0]` | 当前数据字内的推进字节位置 |
| `i_descriptor_response_forward` | 输入 | 1 位 | 当前缓存返回可以直接供描述符使用 |
| `i_incoming_next_tile_fast` | 输入 | 1 位 | 输入描述符继承下一空间分块位置 |
| `i_incoming_next_position_fast` | 输入 | 1 位 | 输入描述符复用下一空间窗口 |
| `i_incoming_skip_tap` | 输入 | 1 位 | 输入描述符跳过一个卷积核位置 |
| `i_window_next_ch` | 输入 | `[15:0]` | 保存窗口的组内起始通道 |
| `i_cache_rsp_data` | 输入 | `[p_cache_read_width-1:0]` | 缓存返回的数据字 |
| `i_pred_cfg_busy` | 输入 | 1 位 | 预测器正在更新配置 |
| `i_cache_cfg_pending` | 输入 | 1 位 | 缓存配置仍待提交 |
| `i_pred_cfg_pending` | 输入 | 1 位 | 预测器配置仍待提交 |
| `i_geometry_tile` | 输入 | 1 位 | 当前分块采用几何计算路径 |
| `i_incoming_fast` | 输入 | 1 位 | 输入描述符可复用已准备的上下文 |
| `i_incoming_padding` | 输入 | 1 位 | 输入描述符的首个位置需要填充 |
| `i_incoming_addr` | 输入 | `[31:0]` | 输入描述符的首个字节地址 |
| `i_incoming_address_candidates` | 输入 | `[9:0][31:0]` | 输入描述符的十种字节地址候选 |
| `i_current_q_remainder` | 输入 | `[15:0]` | 小范围归约解码的组内余数 |
| `i_next_word_o_equal` | 输入 | 1 位 | 下一字节位置命中保存的数据字 |
| `i_next_saved_word_equal` | 输入 | 1 位 | 下一卷积核位置与原保存字标签匹配 |
| `i_incoming_word_candidates` | 输入 | `[9:0][1:0]` | 十个来源与保存字及运行字的匹配结果 |
| `i_incoming_word_select` | 输入 | `[9:0]` | 描述符来源的完整互斥选择位 |
| `i_incoming_word_o_equal` | 输入 | 1 位 | 输入描述符命中保存的数据字 |
| `i_incoming_live_word_o_equal` | 输入 | 1 位 | 输入描述符命中当前返回的数据字 |
| `i_row_base_valid` | 输入 | 1 位 | 当前行起点上下文有效 |
| `i_coordinate_address_valid` | 输入 | 1 位 | 当前输入坐标和地址上下文有效 |
| `i_row_coordinate_valid` | 输入 | 1 位 | 下一行的输入坐标上下文有效 |
| `i_row_request_valid` | 输入 | 1 位 | 下一行请求的寄存地址与元数据有效 |
| `i_row_request_address` | 输入 | `[31:0]` | 已提前保存的下一行请求地址 |
| `i_row_request_padding` | 输入 | 1 位 | 已提前保存的下一行填充资格 |
| `i_next_row_padding` | 输入 | 1 位 | 下一行起点需要填充 |
| `i_next_tap_padding` | 输入 | 1 位 | 下一卷积核位置需要填充 |
| `i_incoming_tap_wrap_q` | 输入 | 1 位 | 保存的输入卷积核列发生回绕 |
| `i_next_row_addr` | 输入 | `[31:0]` | 下一行起点的字节地址 |
| `i_next_tap_addr` | 输入 | `[31:0]` | 下一卷积核位置的字节地址 |
| `i_channel_accept_fire` | 输入 | 1 位 | 当前周期接受快速描述符的通道状态 |
| `i_committing_tile_packed` | 输入 | `[p_prepared_tile_width-1:0]` | 当前提交的完整描述符字段 |
| `i_tile_commit` | 输入 | 1 位 | 当前周期提交描述符 |
| `i_stream_operation_accept` | 输入 | 1 位 | 已接受且继续当前分块的输出传输 |
| `i_stream_transfer_accept` | 输入 | 1 位 | 已接受且未被空闲阶段提交替代的输出传输 |
| `i_committing_saved_word_hit` | 输入 | 1 位 | 提交描述符命中保存的数据字 |
| `i_committing_live_word_hit` | 输入 | 1 位 | 提交描述符命中当前返回的数据字 |
| `i_next_row_word_match` | 输入 | `[1:0]` | 下一行与保存字及运行字的标签匹配 |
| `i_next_row_saved_match` | 输入 | 1 位 | 下一行与原保存字标签的独立匹配结果 |
| `i_incoming_advanced_word_match` | 输入 | `[1:0]` | 窗口分块及跳核候选的数据字匹配 |
| `i_group_shape_o_valid` | 输入 | 1 位 | 通道组形状支持直接位选择解码 |
| `o_wr_data` | 输出 | `logic signed [15:0] [p_lanes]`（非打包数组） | 各输出通道的有符号样本 |
| `o_wr_mask` | 输出 | `[p_lanes-1:0]` | 各输出通道的有效掩码 |
| `o_group_range_channel` | 输出 | `[5:0][15:0]` | 六种通道范围候选的起始通道 |
| `o_initial_group_remaining` | 输出 | `[16:0]` | 当前分块起点的完整剩余通道数 |
| `o_initial_group_relation` | 输出 | `[2:0]` | 当前起始通道高段的加一相等、相等、小于标志 |
| `o_group_range_next` | 输出 | `[5:0][p_saved_group_lanes:0]` | 六种起始通道对应的组末范围标志 |
| `o_cfg_next_group` | 输出 | `[32:0]` | 配置对应的下一组归约位置 |
| `o_cfg_skip_group` | 输出 | `[32:0]` | 配置对应的跳核归约位置 |
| `o_chunk_lane_allowed` | 输出 | `[p_lanes-1:0]` | 本次输出的逐通道范围许可 |
| `o_chunk_selected` | 输出 | `[p_lanes:0]` | 本次输出长度的独热选择 |
| `o_chunk_reaches_end` | 输出 | 1 位 | 本次输出到达分块末列 |
| `o_ch_q` | 输出 | `[15:0]` | 保存的运行通道位置 |
| `o_addr` | 输出 | `[31:0]` | 保存的运行字节地址 |
| `o_current_word_hit` | 输出 | 1 位 | 当前运行地址命中保存的数据字 |
| `o_chunk_count` | 输出 | `[p_chunk_count_w-1:0]` | 本次输出的有效通道数 |
| `o_cache_req_valid` | 输出 | 1 位 | 当前缓存读取请求有效 |
| `o_cache_rsp_ready` | 输出 | 1 位 | 当前周期允许接收缓存返回 |
| `o_stream_next_request` | 输出 | 1 位 | 流式推进发起下一读取 |
| `o_next_row_request` | 输出 | 1 位 | 跨行推进发起下一读取 |
| `o_request_stream_context` | 输出 | 1 位 | 当前请求采用流式上下文 |
| `o_future_request` | 输出 | 1 位 | 当前输出推进后需要读取下一个完整数据字 |
| `o_request_row_context` | 输出 | 1 位 | 当前请求采用下一行上下文 |
| `o_request_tap_context` | 输出 | 1 位 | 当前请求采用下一卷积核上下文 |
| `o_active_after_chunk` | 输出 | 1 位 | 本次推进后仍处于有效归约范围 |
| `o_incoming_context` | 输出 | 1 位 | 当前输入描述符的快速读取上下文有效 |
| `o_incoming_word_hit` | 输出 | 1 位 | 输入描述符命中可直接使用的数据字 |
| `o_incoming_tile_group_fits` | 输出 | `[1:0]` | 窗口及当前起点的输入分块未越过通道组 |
| `o_cache_req_addr` | 输出 | `[31:0]` | 当前缓存读取请求的字节地址 |
| `o_stream_request_addr` | 输出 | `[31:0]` | 流式推进所需的下一读取地址 |
| `o_cache_config_valid` | 输出 | 1 位 | 缓存配置当前可以提交 |
| `o_incoming_tap_wrap` | 输出 | 1 位 | 输入描述符推进后卷积核列回绕 |
| `o_next_q_current` | 输出 | `[32:0]` | 本次输出后的完整归约位置 |
| `o_group_end_o_equal` | 输出 | 1 位 | 本次输出到达通道组末尾 |
| `o_stream_advance_state` | 输出 | `conv_im2col_frontend_pkg::st_t` | 本次输出后采用的前端运行状态 |

### `conv_im2col_stream` 直接子实例

下表列出模块源代码中的全部 32 个直接实例声明。`generate` 循环会按参数展开多个实例；互斥分支只在相应参数条件下存在。图中按功能划分数据通路，组合逻辑和跨图信号使用实际信号名称表示。

| 用途 | 直接实例 |
|---|---|
| 地址及通道范围准备 | `u_step_address`、`u_initial_group_remaining`、`g_tile_group_range[].g_remaining.u_range`、`g_tile_group_range[].g_short_remaining.u_low_range`、`g_tile_group_range[].g_short_remaining.u_group_context`、`g_tile_group_range[].g_short_remaining.u_result`、`g_tile_group_range[].g_split.u_high_next` |
| 数据字推进和剩余范围 | `g_short_word_advance.g_tag[].u_match`、`g_short_word_advance.u_word_progress`、`u_stream_request_word`、`u_stream_request_reference`、`g_stream_remaining.u_column_after`、`g_stream_remaining.u_active_after` |
| 请求、字命中及通道组 | `u_request_context`、`u_channel_word_match`、`u_word_hits`、`u_request_control`、`g_group_end_wide.u_group_end`、`g_short_group_lane.u_ranges`、`g_short_group_lane.u_group_progress` |
| 传输及格式化 | `g_direct_chunk_end.u_end`、`u_formatter` |
| 译码及范围选择 | `u_decode_index_match`、`g_range_data_choice.g_registered_choice.u_selection`、`g_range_data_choice.g_direct_choice.u_value`、`u_channel_data` |
| 配置、地址和状态 | `u_cfg_skip_group`、`u_address_choice`、`g_saved_word_range.u_word_range`、`g_saved_word_range.g_parallel_descriptor.u_range`、`g_active_lane_update[].g_source[].g_count.g_descriptor_threshold.u_active`、`u_stream_control` |

#### 地址及范围准备

![地址步进和初始组余量](../figures/conv-stream/top-a-address.png)

图示范围：地址低位选择、初始组余量和两个下一字地址候选；方框内列出与父级逻辑的连接。

![分块组范围检查](../figures/conv-stream/top-a-range.png)

图示范围：两种分块范围分支及低段比较、高段上下文到结果选择的连接；生成条件列于图中。

![保存字匹配和推进](../figures/conv-stream/top-a-word.png)

图示范围：固定步长字标签匹配与字推进之间的 `shared_word_equal`；匹配结果经父级组合逻辑参与参考命中的路径以文字列出。

![流式剩余范围](../figures/conv-stream/top-a-format.png)

图示范围：列范围和有效归约范围的两个并行实例及其父级信号。

#### 请求和缓存字复用

![请求资格和缓存字复用](../figures/conv-stream/top-b-requests.png)

图示范围：`u_word_hits`、`u_request_context` 和 `u_request_control` 之间的直接连接及相关输入。`stream_request_eligible` 和 `row_request_eligible` 还用于父级输出请求计算。

#### 通道组及寄存范围

![通道组、末列与样本输出](../figures/conv-stream/top-group-datapath.png)

图示范围：短通道分支中 `u_ranges` 的通道资格分别送至 `u_end` 和父级掩码逻辑，掩码再送至 `u_formatter`；`u_group_progress` 并行计算组末和剩余条件。图中仅列出与这些路径相关的端口。

![译码匹配和通道组范围寄存](../figures/conv-stream/top-c-network-group.png)

图示范围：寄存描述符分支中，`u_decode_index_match` 到 `u_selection`，以及选中范围到 `group_range_q` 的连接。

![字节范围选择和保存](../figures/conv-stream/top-c-network-word.png)

图示范围：非寄存描述符分支中，`u_word_range` 的字节范围经 `u_range` 和父级选择逻辑送至 `word_available_q`；其他参数分支在图中说明。

字推进图中的间接参考命中路径为：每个 `u_match` 产生 `shared_word_equal[word_step]`；父级根据每个步长的 `offset_sum` 选择对应的 `shared_word_equal`，并结合 `WAIT_WORD`、`i_word_valid` 和地址对齐条件计算 `step_saved_hit[step]`。所有步长的 `step_saved_hit` 与 `o_chunk_selected` 按位相与后归约或，连接 `u_word_progress.i_reference`。`u_word_progress.i_equal` 则直接接收完整的 `shared_word_equal` 数组。

#### 直接实例的端口连接

下列图分别展开各实例的端口与父级网络。各图标题给出生成条件；跨实例的数据传递参见上面的分图及正文。每张图对应的可编辑 Draw.io 图源与 PNG 位于同一目录，并使用相同文件名。

![通道字标签比较实例](../figures/conv-stream/top-b-extra-01-u_channel_word_match.png)

图示范围：`u_channel_word_match` 的输入标签和比较输出。

![宽通道组末比较实例](../figures/conv-stream/top-b-extra-02-u_group_end.png)

图示范围：`p_lanes > 16` 时的 `u_group_end` 加法相等比较。

![通道组范围实例](../figures/conv-stream/top-b-extra-03-u_ranges.png)

图示范围：`p_lanes <= 16` 时的 `u_ranges` 输入、输出及父级网络。

![通道组推进实例](../figures/conv-stream/top-b-extra-04-u_group_progress.png)

图示范围：`p_lanes <= 16` 时的 `u_group_progress` 输入、输出及父级网络。

![传输末列实例](../figures/conv-stream/top-b-extra-05-u_end.png)

图示范围：`u_end` 的范围输入、格式控制和行末输出。

![样本格式化实例](../figures/conv-stream/top-b-extra-06-u_formatter.png)

图示范围：`u_formatter` 的缓存字、字节偏移、格式、掩码和样本输出。

![归约索引匹配实例](../figures/conv-stream/top-c-01-u_decode_index_match.png)

图示范围：`u_decode_index_match` 的两个比较输入和 `decode_index_matches` 输出。

![寄存描述符范围选择实例](../figures/conv-stream/top-c-02-u_selection.png)

图示范围：寄存描述符分支中 `u_selection` 的控制、候选范围和输出。

![直接描述符范围选择实例](../figures/conv-stream/top-c-03-u_value.png)

图示范围：直接描述符分支中 `u_value` 的选择、候选范围及输出。

![通道数据选择实例](../figures/conv-stream/top-c-04-u_channel_data.png)

图示范围：`u_channel_data` 的选择位、候选通道值及输出。

![配置跨组计算实例](../figures/conv-stream/top-c-05-u_cfg_skip_group.png)

图示范围：`u_cfg_skip_group` 的归约起点、组宽和计算结果。

![地址写入选择实例](../figures/conv-stream/top-c-06-u_address_choice.png)

图示范围：`u_address_choice` 的提交、传输、行列及地址状态条件和选择位。

![字内范围计算实例](../figures/conv-stream/top-c-07-u_word_range.png)

图示范围：`u_word_range` 的地址低位来源、推进条件和范围输出。

![字内范围选择实例](../figures/conv-stream/top-c-08-u_range.png)

图示范围：直接描述符分支中 `u_range` 的选择位、范围候选和输出。

![有效范围阈值实例](../figures/conv-stream/top-c-09-u_active.png)

图示范围：各 `lane` 的描述符有效范围阈值比较实例。

![流式推进控制实例](../figures/conv-stream/top-c-10-u_stream_control.png)

图示范围：`u_stream_control` 的行、列、组、缓存命中和请求条件，以及状态和请求选择输出。
