# 流式传输和缓存访问

`conv_im2col_stream` 的输出传输条件为 `i_wr_valid && i_wr_ready`。在流式推进和下一行推进的读取请求中，此条件分别与预先计算的 `stream_request_eligible`、`row_request_eligible` 相与。`o_cache_rsp_ready` 在 `WAIT_WORD` 状态且 `i_wr_ready || i_cache_rsp_error` 时为 1；读取错误因此可以在下游未就绪时被接收。请求地址按卷积核位置、输入描述符、下一行、流式下一字和当前地址的顺序选择，具体选择条件见源代码。

`i_cache_req_ready` 影响推进后的状态：选定的流式读取请求，或者满足下一行读取条件的行请求，被缓存接受时将目标状态设置为 `WAIT_WORD`；尚未接受时保留 `FETCH`。在已寄存描述符路径中，地址推进使用输入 `i_stream_operation_accept` 和 `i_stream_transfer_accept`；描述符提交参与地址更新选择。`i_rst_n` 为异步低有效复位，地址和通道位置寄存器复位为零。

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
| `i_tile_q_before_end` | 输入 | 1 位 | 输入累加起点小于累加长度 |
| `i_last_group_channel_q` | 输入 | `[15:0]` | 保存的通道组末位置 |
| `i_window_group_remaining_q` | 输入 | `[16:0]` | 保存窗口起点的剩余通道数 |
| `i_q0` | 输入 | `[31:0]` | 当前分块的累加起点 |
| `i_col_idx` | 输入 | `[p_tile_count_w-1:0]` | 当前输出列位置 |
| `i_cols_q` | 输入 | `[p_tile_count_w-1:0]` | 当前分块的总列数 |
| `i_active_cols_q` | 输入 | `[p_tile_count_w-1:0]` | 当前分块的有效累加列数 |
| `i_row_last_q` | 输入 | 1 位 | 当前输出处于分块末行 |
| `i_past_active_q` | 输入 | 1 位 | 当前输出已经越过有效累加范围 |
| `i_narrow_output` | 输入 | 1 位 | 输出受总线窄通道范围限制 |
| `i_ch0_q` | 输入 | `[15:0]` | 当前分块保存的组内起始通道 |
| `i_ch0` | 输入 | `[31:0]` | 当前行使用的组内起始通道 |
| `i_q_current` | 输入 | `[32:0]` | 当前输出的完整累加位置 |
| `i_channel_addr` | 输入 | `[31:0]` | 当前通道的字节地址 |
| `i_pad_q` | 输入 | 1 位 | 当前输入位置需要填充 |
| `i_word_buf` | 输入 | `[p_cache_read_width-1:0]` | 保存的缓存数据字 |
| `i_saved_word_addr` | 输入 | `[31:0]` | 运行寄存器保存的数据字地址 |
| `i_word_addr` | 输入 | `[31:0]` | 保存数据字的字节地址 |
| `i_word_valid` | 输入 | 1 位 | 保存的数据字有效 |
| `i_decode_index` | 输入 | `[31:0]` | 当前累加位置的解码索引 |
| `i_decode_inner` | 输入 | `[31:0]` | 当前累加位置解码得到的组内通道 |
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
| `i_current_q_remainder` | 输入 | `[15:0]` | 小范围累加位置解码的组内余数 |
| `i_next_word_o_equal` | 输入 | 1 位 | 下一字节位置命中保存的数据字 |
| `i_next_saved_word_equal` | 输入 | 1 位 | 下一卷积核位置与原保存字标签匹配 |
| `i_incoming_word_candidates` | 输入 | `[9:0][1:0]` | 十个来源与保存字及运行字的匹配结果 |
| `i_incoming_word_select` | 输入 | `[9:0]` | 描述符来源的完整互斥选择位 |
| `i_incoming_word_o_equal` | 输入 | 1 位 | 输入描述符命中保存的数据字 |
| `i_incoming_live_word_o_equal` | 输入 | 1 位 | 输入描述符命中当前返回的数据字 |
| `i_row_base_valid` | 输入 | 1 位 | 当前行起点上下文有效 |
| `i_coordinate_address_valid` | 输入 | 1 位 | 当前输入坐标和地址上下文有效 |
| `i_row_coordinate_valid` | 输入 | 1 位 | 下一行的输入坐标上下文有效 |
| `i_row_request_valid` | 输入 | 1 位 | 下一行请求的寄存地址与请求信息有效 |
| `i_row_request_address` | 输入 | `[31:0]` | 已提前保存的下一行请求地址 |
| `i_row_request_padding` | 输入 | 1 位 | 已提前保存的标志，表示下一行需要输出填充值 |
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
| `o_cfg_next_group` | 输出 | `[32:0]` | 配置对应的下一组累加位置 |
| `o_cfg_skip_group` | 输出 | `[32:0]` | 配置对应的跳核累加位置 |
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
| `o_active_after_chunk` | 输出 | 1 位 | 本次推进后仍处于有效累加范围 |
| `o_incoming_context` | 输出 | 1 位 | 当前输入描述符的快速读取上下文有效 |
| `o_incoming_word_hit` | 输出 | 1 位 | 输入描述符命中可直接使用的数据字 |
| `o_incoming_tile_group_fits` | 输出 | `[1:0]` | 窗口及当前起点的输入分块未越过通道组 |
| `o_cache_req_addr` | 输出 | `[31:0]` | 当前缓存读取请求的字节地址 |
| `o_stream_request_addr` | 输出 | `[31:0]` | 流式推进所需的下一读取地址 |
| `o_cache_config_valid` | 输出 | 1 位 | 缓存配置当前可以提交 |
| `o_incoming_tap_wrap` | 输出 | 1 位 | 输入描述符推进后卷积核列回绕 |
| `o_next_q_current` | 输出 | `[32:0]` | 本次输出后的完整累加位置 |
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

地址低位选择、初始组余量和下一字地址计算分别由以下实例完成。`u_step_address` 在 `p_chunk_count_w + 1 < 32 && p_lanes <= 16` 时生成，其余三个实例始终存在。

| 实例 | 端口 | 父级信号或常量 |
|---|---|---|
| `u_step_address` | `i_select` | `o_chunk_selected` |
| `u_step_address` | `i_data` | `low_for_step` |
| `u_step_address` | `o_data` | `address_low` |
| `u_initial_group_remaining` | `i_a` | `{1'b0, i_c.group_c}` |
| `u_initial_group_remaining` | `i_b` | `~{1'b0, i_ch0_q}` |
| `u_initial_group_remaining` | `i_carry` | `1'b1` |
| `u_initial_group_remaining` | `o_sum` | `initial_group_remaining_value` |
| `u_initial_group_remaining` | `o_carry` | `unused_initial_group_carry` |
| `u_stream_request_word` | `i_value` | `request_increment_i_value` |
| `u_stream_request_word` | `i_enable` | `request_increment_i_enable` |
| `u_stream_request_word` | `o_result` | `request_increment_o_result` |
| `u_stream_request_reference` | `i_a` | `request_increment_i_value` |
| `u_stream_request_reference` | `i_b` | `(32-p_word_shift)'(1)` |
| `u_stream_request_reference` | `i_carry` | `1'b0` |
| `u_stream_request_reference` | `o_sum` | `request_increment_reference` |
| `u_stream_request_reference` | `o_carry` | `request_increment_reference_carry` |

`request_increment_i_enable` 固定为 `1'b1`。输入地址已知时选择 `u_stream_request_word` 的结果；含未知位时使用 `u_stream_request_reference` 的结果。

![分块组范围检查](../figures/conv-stream/tile-group-range-short.png)

图示 `p_tile_count_w < 16 && p_rw <= p_tile_count_w` 时的范围检查。`source=0` 使用保存的组余量；`source=1` 的 `u_low_range` 产生 `low_borrow`、`low_less` 和 `default_allows`，`u_group_context` 提供 `high_before`、`high_equal` 和 `high_next_equal`，`u_result` 组合上述结果。可编辑图源：[`tile-group-range-short.drawio`](../figures/conv-stream/tile-group-range-short.drawio)。

当 `p_tile_count_w < 16 && p_rw > p_tile_count_w` 时，两个来源使用拆分比较，高位借助 `u_high_next` 判定进位后的相等关系；当 `p_tile_count_w >= 16` 时，使用完整宽度的通道起点与请求列数比较。`source=0` 的起始通道为 `i_window_next_ch`，`source=1` 使用 `i_ch0_q`；`i_tile_cols=0` 时请求列数取 `p_size`。

![保存字匹配和推进](../figures/conv-stream/word-progress-path.png)

图示范围：固定步长字标签匹配到 `u_word_progress` 的直接输入与参考命中计算；短通道分支要求 `p_lanes <= 16 && p_lanes <= p_cache_read_bytes`。可编辑图源：[`word-progress-path.drawio`](../figures/conv-stream/word-progress-path.drawio)。

当 `p_tile_count_w >= p_chunk_count_w` 时，两个并行实例分别计算传输后是否还有分块列和有效累加位置；其相同端口接收同一父级信号。

| 端口 | `u_column_after` 父级信号 | `u_active_after` 父级信号 |
|---|---|---|
| `i_first_allowed` | `column_lane_allowed_q[0]` | `active_lane_allowed_q[0]` |
| `i_static_lane` | `static_lane` | `static_lane` |
| `i_word_s8` | `word_lane_s8` | `word_lane_s8` |
| `i_word_s16` | `word_lane_s16` | `word_lane_s16` |
| `i_input_s16` | `i_c.input_s16` | `i_c.input_s16` |
| `i_after_lane` | `column_after_lane` | `active_after_lane` |
| `i_word_output` | `i_word_output_q` | `i_word_output_q` |
| `o_after` | `column_after_chunk` | `o_active_after_chunk` |

#### 请求和缓存字复用

![请求资格与缓存字命中](../figures/conv-stream/request-context-path.png)

图示范围：`u_word_hits`、`u_request_context` 和 `u_request_control` 之间的主要连接。`stream_request_eligible` 和 `row_request_eligible` 还用于父级输出请求计算。可编辑图源：[`request-context-path.drawio`](../figures/conv-stream/request-context-path.drawio)。

#### 通道组及寄存范围

![通道组范围与样本掩码](../figures/conv-stream/group-mask-path.png)

图示范围：`p_lanes <= 16` 时，`u_ranges` 输出各通道是否有效的标志，分别送至 `u_end` 和父级掩码逻辑，掩码再送至 `u_formatter`；`u_group_progress` 并行计算是否到达组末，以及推进后是否仍有有效通道。`u_end` 还要求 `p_tile_count_w >= p_chunk_count_w`。各实例的完整端口列于本节后部。可编辑图源：[`group-mask-path.drawio`](../figures/conv-stream/group-mask-path.drawio)。

![译码匹配和通道组范围寄存](../figures/conv-stream/group-range-register-path.png)

图示范围：`p_lanes <= 16`、寄存描述符分支及输入已知时，`u_decode_index_match` 到 `u_selection`，以及选中范围到 `group_range_q` 的连接。`group_range_q` 在 `i_rst_n` 低电平时异步清零；`|range_update_select` 有效时在 `i_clk` 上升沿写入，否则保持。仿真输入含未知位时，`range_update_value` 使用参考选择逻辑。可编辑图源：[`group-range-register-path.drawio`](../figures/conv-stream/group-range-register-path.drawio)。

![字节范围选择和保存](../figures/conv-stream/word-range-register-path.png)

图示范围：启用 `p_saved_word_range` 且未启用 `p_register_descriptor` 时，`u_word_range` 的运行地址范围与描述符候选范围分别构成 `range_data`，由 `u_range` 根据 `range_select` 选择，结果送至 `word_available_q`。输入已知时，`available_write_value` 取 `parallel_available`；仿真输入含未知位时使用 `next_available`。`word_available_q` 异步复位置为全 1，`|address_update_select` 有效时在 `i_clk` 上升沿写入，否则保持。启用寄存描述符时使用运行来源与提交来源的选择结果；未启用 `p_saved_word_range` 时 `word_available_q` 为零。可编辑图源：[`word-range-register-path.drawio`](../figures/conv-stream/word-range-register-path.drawio)。

字推进图中的间接参考命中路径为：每个 `u_match` 产生 `shared_word_equal[word_step]`；父级根据每个步长的 `offset_sum` 选择对应的 `shared_word_equal`，并结合 `WAIT_WORD`、`i_word_valid` 和地址对齐条件计算 `step_saved_hit[step]`。所有步长的 `step_saved_hit` 与 `o_chunk_selected` 按位相与，再对结果的各位取或，连接 `u_word_progress.i_reference`。`u_word_progress.i_equal` 则直接接收完整的 `shared_word_equal` 数组。

#### 直接实例的端口连接

下列各项说明实例的端口与父级网络；跨实例的数据传递参见上面的分图及正文。

`u_channel_word_match` 比较当前地址与保存字地址的标签：

| 实例端口 | 父级信号 |
|---|---|
| `i_a` | `o_addr[31:p_word_shift]` |
| `i_b` | `i_word_addr[31:p_word_shift]` |
| `o_equal` | `channel_word_equal` |

`p_lanes > 16` 时，`g_group_end_wide.u_group_end` 的连接如下。
其中 `group_end_i_a={1'b0,o_ch_q}`，`group_end_i_b=17'(o_chunk_count)`，
`group_end_i_target={1'b0,i_c.group_c}`，`group_end_i_carry_in=1'b0`。

| 实例端口 | 父级信号 |
|---|---|
| `i_a` | `group_end_i_a` |
| `i_b` | `group_end_i_b` |
| `i_target` | `group_end_i_target` |
| `i_carry_in` | `group_end_i_carry_in` |
| `o_equal` | `o_group_end_o_equal` |

`p_lanes <= 16` 时，`g_short_group_lane.u_ranges` 的连接如下：

| 实例端口 | 父级信号 |
|---|---|
| `i_cfg_group_c` | `i_cfg.group_c` |
| `i_group_c` | `i_c.group_c` |
| `i_channel` | `o_ch_q` |
| `i_channel_source` | `o_group_range_channel` |
| `i_range` | `group_range_q` |
| `i_active_lane` | `active_lane_allowed_q` |
| `i_column_lane` | `column_lane_allowed_q` |
| `i_word_lane` | `word_lane_allowed` |
| `i_chunk_selected` | `o_chunk_selected` |
| `i_chunk_lane` | `o_chunk_lane_allowed` |
| `i_narrow_output` | `i_narrow_output` |
| `i_word_output_q` | `i_word_output_q` |
| `o_cfg_range` | `group_range_cfg` |
| `o_next_range` | `o_group_range_next` |
| `o_transfer_range` | `group_transfer_range` |
| `o_lane_allowed` | `group_lane_allowed` |
| `o_after_chunk` | `unused_group_after_chunk` |

同一参数范围内，`g_short_group_lane.u_group_progress` 的连接如下：

| 实例端口 | 父级信号 |
|---|---|
| `i_group_range` | `group_range_q[p_lanes:0]` |
| `i_active_lane` | `active_lane_allowed_q[p_lanes-1:0]` |
| `i_column_lane` | `column_lane_allowed_q[p_lanes-1:0]` |
| `i_static_lane` | `static_lane` |
| `i_word_s8` | `word_lane_s8` |
| `i_word_s16` | `word_lane_s16` |
| `i_narrow_output` | `i_narrow_output` |
| `i_past_active` | `i_past_active_q` |
| `i_word_output` | `i_word_output_q` |
| `i_input_s16` | `i_c.input_s16` |
| `o_end` | `o_group_end_o_equal` |
| `o_after` | `group_after_chunk` |

当 `p_tile_count_w >= p_chunk_count_w` 时，`g_direct_chunk_end.u_end` 的连接如下：

| 实例端口 | 父级信号 |
|---|---|
| `i_column_lane` | `column_lane_allowed_q` |
| `i_group_lane` | `group_lane_allowed` |
| `i_active_lane` | `active_lane_allowed_q[p_lanes-1:0]` |
| `i_word_s8` | `word_lane_s8` |
| `i_word_s16` | `word_lane_s16` |
| `i_narrow_output` | `i_narrow_output` |
| `i_past_active` | `i_past_active_q` |
| `i_word_output` | `i_word_output_q` |
| `i_input_s16` | `i_c.input_s16` |
| `o_end` | `o_chunk_reaches_end` |

`u_formatter` 的输入字在 `WAIT_WORD` 时选择 `i_cache_rsp_data`，其他情况下选择 `i_word_buf`。
该实例的端口连接如下：

| 实例端口 | 父级信号 |
|---|---|
| `i_word` | `stream_word` |
| `i_byte_offset` | `o_addr[p_word_shift-1:0]` |
| `i_stream_context` | `stream_context` |
| `i_input_s16` | `i_c.input_s16` |
| `i_input_offset` | `i_c.input_offset[8:0]` |
| `i_mask` | `o_wr_mask` |
| `o_data` | `o_wr_data` |

`u_decode_index_match` 的连接如下：

| 实例端口 | 父级信号 |
|---|---|
| `i_a` | `i_decode_index` |
| `i_b` | `i_q0` |
| `o_equal` | `decode_index_matches` |

当 `p_lanes <= 16 && p_register_descriptor` 时，`u_selection` 的连接如下：

| 实例端口 | 父级信号 |
|---|---|
| `i_state` | `i_state` |
| `i_q_nonzero` | `q_nonzero` |
| `i_group_shape` | `i_group_shape_o_valid` |
| `i_group_three` | `i_c.group_c == 16'd3` |
| `i_q_before_limit` | `range_q_before_limit` |
| `i_decode_match` | `decode_index_matches` |
| `i_configure` | `range_update_select[1]` |
| `i_commit` | `range_commit_context` |
| `i_chunk_end` | `o_chunk_reaches_end` |
| `i_candidate` | `range_candidate` |
| `o_select` | `range_data_select` |
| `o_value` | `selected_range_value` |

当 `p_lanes <= 16 && !p_register_descriptor` 时，`u_value` 的连接如下：

| 实例端口 | 父级信号 |
|---|---|
| `i_select` | `range_data_select` |
| `i_data` | `range_candidate` |
| `o_data` | `selected_range_value` |

`u_channel_data` 的连接如下：

| 实例端口 | 父级信号 |
|---|---|
| `i_select` | `channel_data_select` |
| `i_data` | `channel_data_candidate` |
| `o_data` | `channel_selected_value` |

`u_cfg_skip_group` 的连接如下：

| 实例端口 | 父级信号 |
|---|---|
| `i_reduction` | `i_q0` |
| `i_group_channels` | `i_c.group_c` |
| `o_result` | `o_cfg_skip_group` |

`u_address_choice` 的连接如下：

| 实例端口 | 父级信号 |
|---|---|
| `i_commit` | `i_tile_commit` |
| `i_invalid` | `committing_tile.invalid` |
| `i_fast` | `committing_tile.fast` |
| `i_transfer` | `address_transfer_write` |
| `i_chunk_end` | `o_chunk_reaches_end` |
| `i_row_last` | `i_row_last_q` |
| `i_row_valid` | `i_row_base_valid` |
| `i_geometry` | `i_geometry_tile` |
| `i_column_advance` | `address_column_advance` |
| `i_group_end` | `o_group_end_o_equal` |
| `i_coordinate_valid` | `i_coordinate_address_valid` |
| `i_address_channel` | `i_state[$clog2(ADDRESS_CHANNEL)]` |
| `o_select` | `address_update_select` |

启用 `p_saved_word_range` 时，`u_word_range` 的连接如下：

| 实例端口 | 父级信号 |
|---|---|
| `i_source_low` | `source_low` |
| `i_chunk_end` | `o_chunk_reaches_end` |
| `i_group_end` | `o_group_end_o_equal` |
| `i_coordinate_valid` | `i_coordinate_address_valid` |
| `o_source_available` | `source_available` |
| `o_running_available` | `running_available` |

当 `p_saved_word_range && !p_register_descriptor` 时，`u_range` 的连接如下：

| 实例端口 | 父级信号 |
|---|---|
| `i_select` | `range_select` |
| `i_data` | `range_data` |
| `o_data` | `parallel_available` |

描述符有效范围比较中，`u_active` 对每个 `lane` 使用 `source=0`：

| 实例端口 | 父级信号 |
|---|---|
| `i_count` | `active_update_candidate[source]` |
| `o_above` | `candidate_allowed[source]` |

`u_stream_control` 的连接如下：

| 实例端口 | 父级信号 |
|---|---|
| `i_chunk_end` | `o_chunk_reaches_end` |
| `i_row_last` | `i_row_last_q` |
| `i_row_base_valid` | `i_row_base_valid` |
| `i_geometry_tile` | `i_geometry_tile` |
| `i_next_row_padding` | `i_next_row_padding` |
| `i_next_row_word_hit` | `next_row_word_hit` |
| `i_row_coordinate_valid` | `i_row_coordinate_valid` |
| `i_past_active` | `i_past_active_q` |
| `i_active_after` | `o_active_after_chunk` |
| `i_group_end` | `o_group_end_o_equal` |
| `i_coordinate_address_valid` | `i_coordinate_address_valid` |
| `i_next_tap_padding` | `i_next_tap_padding` |
| `i_next_word_equal` | `i_next_word_o_equal` |
| `i_padding` | `i_pad_q` |
| `i_tap_context` | `o_request_tap_context` |
| `i_word_boundary` | `word_boundary` |
| `i_stream_eligible` | `stream_request_eligible` |
| `o_state` | `stream_static_state` |
| `o_request_selected` | `stream_request_selected` |
| `o_row_selected` | `stream_row_selected` |
| `o_tap_selected` | `stream_tap_selected` |
