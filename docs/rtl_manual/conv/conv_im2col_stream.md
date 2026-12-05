# `conv_im2col_stream`

[卷积模块总览](../conv.md)

## 功能与时序

模块负责流式输出的通道范围、地址推进和写入数据选择。`i_word_buf`、`i_word_addr`、`i_word_valid` 及缓存响应输入提供数据来源；当前分块的通道、列、填充与运行状态共同决定 `o_wr_data`、`o_wr_mask`、缓存请求及推进条件。`i_wr_valid && i_wr_ready` 表示输出被接收，`i_wr_last` 表示当前输出结束分块；请求寄存和描述符寄存相关参数影响内部处理边界。

## 缓存字、填充与分块输出

![数据字的样本格式化](../figures/conv/sample-format-flow.png)

图源：[Draw.io](../figures/conv/sample-format-flow.drawio) · [SVG](../figures/conv/sample-format-flow.svg)。图中展示单个通道的组合计算；通道有效掩码由范围计算产生。

`WAIT_WORD` 状态下 `stream_word` 选择 `i_cache_rsp_data`，其他状态选择 `i_word_buf`。前端的 `word_buf`、`word_addr` 和有效标志保存可复用的数据字及其对齐地址；描述符检查阶段也可选择准备项保存的数据字。`u_formatter` 根据地址低位对字数据移位：INT8 每通道取一个字节，将符号扩展后的值与 `input_offset[8:0]` 相加并保留 9 位结果，再扩展为 16 位；INT16 每通道直接取 16 位有符号值。配置检查要求 INT16 的输入偏移为零且基址按两字节对齐。

每个输出通道是否有效，由分块列范围、通道组范围、有效通道和窄输出设置共同决定；使用数据字时还检查字边界。`o_chunk_count` 和 `o_wr_mask` 描述本次传输可输出的元素数及有效通道。填充状态 `ZERO_STREAM` 中，格式化器对有效通道输出零，且不应用 `input_offset`。前端以 `wr_valid && wr_ready` 接收输出，`stream_operation_accept` 同时要求 `!descriptor_state_context`；通道和地址寄存器按相应状态及更新条件推进。

## 逐信号接口

来源：`rtl/npu/conv/im2col/stream/conv_im2col_stream.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_clk` | 输入 | `1` | 流式输出时钟 |
| `i_rst_n` | 输入 | `1` | 异步低有效复位 |
| `i_cfg_valid` | 输入 | `1` | 输入配置有效 |
| `i_cfg_ready` | 输入 | `1` | 当前周期允许接收配置 |
| `i_cfg` | 输入 | `$bits(conv_im2col_pkg::conv_cfg_t)` | 输入卷积配置 |
| `i_tile_valid` | 输入 | `1` | 输入分块描述符有效 |
| `i_tile_ready` | 输入 | `1` | 当前周期允许接收分块 |
| `i_tile_admission_ready` | 输入 | `1` | 运行状态允许描述符提交 |
| `i_tile_rows` | 输入 | `[p_rw-1:0]` | 输入分块的有效行数 |
| `i_tile_cols` | 输入 | `[p_rw-1:0]` | 输入分块的有效列数 |
| `i_wr_valid` | 输入 | `1` | 输出数据有效 |
| `i_wr_ready` | 输入 | `1` | 下游允许接收输出 |
| `i_wr_last` | 输入 | `1` | 当前输出完成本分块 |
| `i_state` | 输入 | `$bits(conv_im2col_frontend_pkg::st_t)` | 当前前端运行状态 |
| `i_descriptor_check` | 输入 | `1` | 当前运行项处于已寄存描述符的检查周期 |
| `i_descriptor_preview_safe` | 输入 | `1` | 提前读取不会越过待提交项的后续数据字 |
| `i_word_output_q` | 输入 | `1` | 当前输出使用缓存数据字 |
| `i_c` | 输入 | `$bits(conv_im2col_pkg::conv_cfg_t)` | 当前保存的卷积配置 |
| `i_tile_rows_in_range` | 输入 | `1` | 输入分块的全部行处于空间范围内 |
| `i_tile_q_before_end` | 输入 | `1` | 输入累加起点小于累加长度 |
| `i_last_group_channel_q` | 输入 | `[15:0]` | 保存的通道组末位置 |
| `i_window_group_remaining_q` | 输入 | `[16:0]` | 保存窗口起点的剩余通道数 |
| `i_q0` | 输入 | `[31:0]` | 当前分块的累加起点 |
| `i_col_idx` | 输入 | `[p_tile_count_w-1:0]` | 当前输出列位置 |
| `i_cols_q` | 输入 | `[p_tile_count_w-1:0]` | 当前分块的总列数 |
| `i_active_cols_q` | 输入 | `[p_tile_count_w-1:0]` | 当前分块的有效累加列数 |
| `i_row_last_q` | 输入 | `1` | 当前输出处于分块末行 |
| `i_past_active_q` | 输入 | `1` | 当前输出已经越过有效累加范围 |
| `i_narrow_output` | 输入 | `1` | 输出受总线窄通道范围限制 |
| `i_ch0_q` | 输入 | `[15:0]` | 当前分块保存的组内起始通道 |
| `i_ch0` | 输入 | `[31:0]` | 当前行使用的组内起始通道 |
| `i_q_current` | 输入 | `[32:0]` | 当前输出的完整累加位置 |
| `i_channel_addr` | 输入 | `[31:0]` | 当前通道的字节地址 |
| `i_pad_q` | 输入 | `1` | 当前输入位置需要填充 |
| `i_word_buf` | 输入 | `[p_cache_read_width-1:0]` | 保存的缓存数据字 |
| `i_saved_word_addr` | 输入 | `[31:0]` | 运行寄存器保存的数据字地址 |
| `i_word_addr` | 输入 | `[31:0]` | 保存数据字的字节地址 |
| `i_word_valid` | 输入 | `1` | 保存的数据字有效 |
| `i_decode_index` | 输入 | `[31:0]` | 当前累加位置的解码索引 |
| `i_decode_inner` | 输入 | `[31:0]` | 当前累加位置解码得到的组内通道 |
| `i_cache_req_ready` | 输入 | `1` | 缓存允许接收读取请求 |
| `i_cache_rsp_valid` | 输入 | `1` | 缓存返回的数据有效 |
| `i_cache_rsp_error` | 输入 | `1` | 缓存返回读取错误 |
| `i_byte_offset_sum` | 输入 | `[p_word_shift+1:0]` | 当前数据字内的推进字节位置 |
| `i_descriptor_response_forward` | 输入 | `1` | 当前缓存返回可以直接供描述符使用 |
| `i_incoming_next_tile_fast` | 输入 | `1` | 输入描述符继承下一空间分块位置 |
| `i_incoming_next_position_fast` | 输入 | `1` | 输入描述符复用下一空间窗口 |
| `i_incoming_skip_tap` | 输入 | `1` | 输入描述符跳过一个卷积核位置 |
| `i_window_next_ch` | 输入 | `[15:0]` | 保存窗口的组内起始通道 |
| `i_cache_rsp_data` | 输入 | `[p_cache_read_width-1:0]` | 缓存返回的数据字 |
| `i_pred_cfg_busy` | 输入 | `1` | 预测器正在更新配置 |
| `i_cache_cfg_pending` | 输入 | `1` | 缓存配置仍待提交 |
| `i_pred_cfg_pending` | 输入 | `1` | 预测器配置仍待提交 |
| `i_geometry_tile` | 输入 | `1` | 当前分块采用几何计算路径 |
| `i_incoming_fast` | 输入 | `1` | 输入描述符可复用已准备的上下文 |
| `i_incoming_padding` | 输入 | `1` | 输入描述符的首个位置需要填充 |
| `i_incoming_addr` | 输入 | `[31:0]` | 输入描述符的首个字节地址 |
| `i_incoming_address_candidates` | 输入 | `[9:0] [31:0]` | 输入描述符的十种字节地址候选 |
| `i_current_q_remainder` | 输入 | `[15:0]` | 小范围累加位置解码的组内余数 |
| `i_next_word_o_equal` | 输入 | `1` | 下一字节位置命中保存的数据字 |
| `i_next_saved_word_equal` | 输入 | `1` | 下一核位置与原保存字标签匹配 |
| `i_incoming_word_candidates` | 输入 | `[9:0] [1:0]` | 十个来源与保存字及运行字的匹配结果 |
| `i_incoming_word_select` | 输入 | `[9:0]` | 描述符来源的完整互斥选择位 |
| `i_incoming_word_o_equal` | 输入 | `1` | 输入描述符命中保存的数据字 |
| `i_incoming_live_word_o_equal` | 输入 | `1` | 输入描述符命中当前返回的数据字 |
| `i_row_base_valid` | 输入 | `1` | 当前行起点上下文有效 |
| `i_coordinate_address_valid` | 输入 | `1` | 当前输入坐标和地址上下文有效 |
| `i_row_coordinate_valid` | 输入 | `1` | 下一行的输入坐标上下文有效 |
| `i_row_request_valid` | 输入 | `1` | 下一行请求的寄存地址与请求信息有效 |
| `i_row_request_address` | 输入 | `[31:0]` | 已提前保存的下一行请求地址 |
| `i_row_request_padding` | 输入 | `1` | 已提前保存的标志，表示下一行需要输出填充值 |
| `i_next_row_padding` | 输入 | `1` | 下一行起点需要填充 |
| `i_next_tap_padding` | 输入 | `1` | 下一卷积核位置需要填充 |
| `i_incoming_tap_wrap_q` | 输入 | `1` | 保存的输入卷积核列发生回绕 |
| `i_next_row_addr` | 输入 | `[31:0]` | 下一行起点的字节地址 |
| `i_next_tap_addr` | 输入 | `[31:0]` | 下一卷积核位置的字节地址 |
| `i_channel_accept_fire` | 输入 | `1` | 当前周期接受快速描述符的通道状态 |
| `i_committing_tile_packed` | 输入 | `[p_prepared_tile_width-1:0]` | 当前提交的完整描述符字段 |
| `i_tile_commit` | 输入 | `1` | 当前周期提交描述符 |
| `i_stream_operation_accept` | 输入 | `1` | 已接受且继续当前分块的输出传输 |
| `i_stream_transfer_accept` | 输入 | `1` | 已接受且未被空闲阶段提交替代的输出传输 |
| `i_committing_saved_word_hit` | 输入 | `1` | 提交描述符命中保存的数据字 |
| `i_committing_live_word_hit` | 输入 | `1` | 提交描述符命中当前返回的数据字 |
| `i_next_row_word_match` | 输入 | `[1:0]` | 下一行与保存字及运行字的标签匹配 |
| `i_next_row_saved_match` | 输入 | `1` | 下一行与原保存字标签的独立匹配结果 |
| `i_incoming_advanced_word_match` | 输入 | `[1:0]` | 窗口分块及跳核候选的数据字匹配 |
| `i_group_shape_o_valid` | 输入 | `1` | 通道组形状支持直接位选择解码 |
| `o_wr_data` | 输出 | `[15:0]；数组 [p_lanes]` | 各输出通道的有符号样本 |
| `o_wr_mask` | 输出 | `[p_lanes-1:0]` | 各输出通道的有效掩码 |
| `o_group_range_channel` | 输出 | `[5:0] [15:0]` | 六种通道范围候选的起始通道 |
| `o_initial_group_remaining` | 输出 | `[16:0]` | 当前分块起点的完整剩余通道数 |
| `o_initial_group_relation` | 输出 | `[2:0]` | 当前起始通道高段的加一相等、相等、小于标志 |
| `o_group_range_next` | 输出 | `[5:0] [p_saved_group_lanes:0]` | 六种起始通道对应的组末范围标志 |
| `o_cfg_next_group` | 输出 | `[32:0]` | 配置对应的下一组地址增量 |
| `o_cfg_skip_group` | 输出 | `[32:0]` | 配置对应的跳核地址增量 |
| `o_chunk_lane_allowed` | 输出 | `[p_lanes-1:0]` | 本次输出的逐通道范围许可 |
| `o_chunk_selected` | 输出 | `[p_lanes:0]` | 本次输出长度的独热选择 |
| `o_chunk_reaches_end` | 输出 | `1` | 本次输出到达分块末列 |
| `o_ch_q` | 输出 | `[15:0]` | 保存的运行通道位置 |
| `o_addr` | 输出 | `[31:0]` | 保存的运行字节地址 |
| `o_current_word_hit` | 输出 | `1` | 当前运行地址命中保存的数据字 |
| `o_chunk_count` | 输出 | `[p_chunk_count_w-1:0]` | 本次输出的有效通道数 |
| `o_cache_req_valid` | 输出 | `1` | 当前缓存读取请求有效 |
| `o_cache_rsp_ready` | 输出 | `1` | 当前周期允许接收缓存返回 |
| `o_stream_next_request` | 输出 | `1` | 流式推进发起下一读取 |
| `o_next_row_request` | 输出 | `1` | 跨行推进发起下一读取 |
| `o_request_stream_context` | 输出 | `1` | 当前请求采用流式上下文 |
| `o_future_request` | 输出 | `1` | 当前输出推进后需要读取下一个完整数据字 |
| `o_request_row_context` | 输出 | `1` | 当前请求采用下一行上下文 |
| `o_request_tap_context` | 输出 | `1` | 当前请求采用下一卷积核上下文 |
| `o_active_after_chunk` | 输出 | `1` | 本次推进后仍处于有效累加范围 |
| `o_incoming_context` | 输出 | `1` | 当前输入描述符的快速读取上下文有效 |
| `o_incoming_word_hit` | 输出 | `1` | 输入描述符命中可直接使用的数据字 |
| `o_incoming_tile_group_fits` | 输出 | `[1:0]` | 窗口及当前起点的输入分块均未越过通道组 |
| `o_cache_req_addr` | 输出 | `[31:0]` | 当前缓存读取请求的字节地址 |
| `o_stream_request_addr` | 输出 | `[31:0]` | 流式推进所需的下一读取地址 |
| `o_cache_config_valid` | 输出 | `1` | 缓存配置当前可以提交 |
| `o_incoming_tap_wrap` | 输出 | `1` | 输入描述符推进后卷积核列回绕 |
| `o_next_q_current` | 输出 | `[32:0]` | 本次输出后的完整累加位置 |
| `o_group_end_o_equal` | 输出 | `1` | 本次输出到达通道组末尾 |
| `o_stream_advance_state` | 输出 | `$bits(conv_im2col_frontend_pkg::st_t)` | 本次输出后采用的前端运行状态 |
