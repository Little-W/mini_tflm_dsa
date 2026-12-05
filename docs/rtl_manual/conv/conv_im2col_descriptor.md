# `conv_im2col_descriptor`

[卷积模块总览](../conv.md)

## 功能与时序

![提交描述符的字段选择](../figures/conv/descriptor-selection-flow.png)

图示提交描述符的字段选择。`p_register_descriptor` 使能时，提交处理使用保存的描述符；关闭时使用当前准备结果。图源：[Draw.io](../figures/conv/descriptor-selection-flow.drawio) · [SVG](../figures/conv/descriptor-selection-flow.svg)。

模块准备输入分块描述符、复用窗口上下文并保存提交数据。输入包括 `i_tile_valid`、`i_tile_ready`、`i_tile_p0`、`i_tile_q0`、行列数及槽号，另接收几何、缓存字和当前状态上下文；`o_tile_prepared_valid` 指示准备项有效，`o_tile_commit` 指示提交，`o_committing_tile_packed` 提供打包的描述符。`i_commit_request` 表示允许提交准备项，`p_register_descriptor` 决定描述符是否经过寄存路径。模块由 `i_clk` 工作，`i_rst_n` 异步低有效复位。



`i_tile_valid && i_tile_ready` 形成接收事件。直接模式下，该事件同时产生 `o_tile_commit`；寄存模式下，根据 `p_parallel_commit` 选择外部提供的提交允许信号，或等待准备项有效、错误未置位且前端空闲或当前分块结束。`u_bounds` 检查空间位置、累加位置和通道组范围；`u_addresses` 计算候选地址和数据字匹配，`u_prepared_address` 形成准备首地址，`u_commit` 计算提交描述符；`u_word_status` 在有效快速描述符提交时保存数据字命中和填充状态。

`i_tile_p0` 和 `i_tile_q0` 分别给出空间位置与累加位置的起点，`i_tile_rows`、`i_tile_cols` 给出分块范围；参见[输入图像与展开矩阵示例](conv_im2col_frontend.md#输入图像与展开矩阵)及[坐标与地址计算](conv_im2col_geometry.md#坐标与地址计算)。

## 实例层次

![conv_im2col_descriptor 实例层次](../figures/conv/hierarchy/conv_im2col_descriptor.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_im2col_descriptor.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/conv_im2col_descriptor.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_clk` | 输入 | `1` | 描述符处理时钟 |
| `i_rst_n` | 输入 | `1` | 异步低有效复位 |
| `i_cfg_valid` | 输入 | `1` | 新配置有效 |
| `i_cfg_ready` | 输入 | `1` | 当前允许接收新配置 |
| `i_tile_valid` | 输入 | `1` | 输入描述符有效 |
| `i_tile_ready` | 输入 | `1` | 当前允许接收描述符 |
| `i_tile_finish` | 输入 | `1` | 当前分块在本周期完成 |
| `i_commit_request` | 输入 | `1` | 已合并空闲及缓存响应条件，允许提交准备项 |
| `i_tile_p0` | 输入 | `[31:0]` | 输入描述符的空间起点 |
| `i_tile_q0` | 输入 | `[31:0]` | 输入描述符的累加起点 |
| `i_tile_rows` | 输入 | `[p_rw-1:0]` | 输入描述符的有效行数 |
| `i_tile_cols` | 输入 | `[p_rw-1:0]` | 输入描述符的列数，零表示完整分块 |
| `i_tile_slot` | 输入 | `[p_slot_w-1:0]` | 输入描述符的目标缓存槽 |
| `i_tile_group` | 输入 | `[31:0]` | 输入描述符的通道组序号 |
| `i_tile_narrow` | 输入 | `1` | 输入描述符采用窄输出格式 |
| `i_error` | 输入 | `1` | 当前任务出现错误 |
| `i_state` | 输入 | `$bits(conv_im2col_frontend_pkg::st_t)` | 前端当前运行状态 |
| `i_c` | 输入 | `$bits(conv_im2col_pkg::conv_cfg_t)` | 当前卷积配置 |
| `i_reduction_len` | 输入 | `[31:0]` | 当前配置的累加长度 |
| `i_position_count` | 输入 | `[31:0]` | 当前配置的空间位置数量 |
| `i_position_high_minus_one_q` | 输入 | `[p_row_high_w-1:0]` | 空间位置数量高段减一的保存值 |
| `i_last_group_channel_q` | 输入 | `[15:0]` | 通道组末位置的保存值 |
| `i_group_nonzero_q` | 输入 | `1` | 保存的通道组非零标志 |
| `i_initial_group_remaining` | 输入 | `[16:0]` | 当前描述符起点的剩余通道数 |
| `i_initial_group_relation` | 输入 | `[2:0]` | 当前起始通道已保存的高段范围关系 |
| `i_group_range_next` | 输入 | `[5:0] [p_saved_group_lanes:0]` | 各候选通道位置的组内范围标志 |
| `i_p0` | 输入 | `[31:0]` | 当前描述符的空间起点 |
| `i_q0` | 输入 | `[31:0]` | 当前描述符的累加起点 |
| `i_tap0` | 输入 | `[31:0]` | 当前描述符的卷积核位置 |
| `i_next_group_q` | 输入 | `[32:0]` | 下一通道组的累加位置 |
| `i_skip_group_q` | 输入 | `[32:0]` | 跳过一个通道组的累加位置 |
| `i_rows_q` | 输入 | `[p_tile_count_w-1:0]` | 当前描述符保存的有效行数 |
| `i_cols_q` | 输入 | `[p_tile_count_w-1:0]` | 当前描述符保存的列数 |
| `i_ox_q` | 输入 | `[15:0]` | 当前输出列坐标 |
| `i_oy_q` | 输入 | `[15:0]` | 当前输出行坐标 |
| `i_ky0_q` | 输入 | `[15:0]` | 当前描述符的卷积核行 |
| `i_kx0_q` | 输入 | `[15:0]` | 当前描述符的卷积核列 |
| `i_ch0_q` | 输入 | `[15:0]` | 当前描述符的组内起始通道 |
| `i_ky0` | 输入 | `[31:0]` | 扩展后的当前卷积核行 |
| `i_kx0` | 输入 | `[31:0]` | 扩展后的当前卷积核列 |
| `i_ch0` | 输入 | `[31:0]` | 扩展后的组内起始通道 |
| `i_ix` | 输入 | `[p_coord_w-1:0]` | 当前输入水平坐标 |
| `i_iy` | 输入 | `[p_coord_w-1:0]` | 当前输入垂直坐标 |
| `i_row_group_base` | 输入 | `[31:0]` | 当前输出行的通道组字节基址 |
| `i_next_row_group_base` | 输入 | `[31:0]` | 下一输出行的通道组字节基址 |
| `i_addr` | 输入 | `[31:0]` | 当前运行通道的字节地址 |
| `i_word_buf` | 输入 | `[p_cache_read_width-1:0]` | 已经返回并保存的数据字 |
| `i_word_addr` | 输入 | `[31:0]` | 当前操作使用的数据字地址 |
| `i_compare_word_addr` | 输入 | `[31:0]` | 运行寄存器保存的数据字地址 |
| `i_word_forward` | 输入 | `1` | 当前操作选择描述符保存的数据字 |
| `i_word_valid` | 输入 | `1` | 已经保存的数据字有效 |
| `i_incoming_word_hit` | 输入 | `1` | 输入描述符命中可复用数据字 |
| `i_prepared_word_tag` | 输入 | `[31-p_word_shift:0]` | 已准备描述符实际首地址的数据字标签 |
| `i_descriptor_response_forward` | 输入 | `1` | 当前返回数据可直接供输入描述符使用 |
| `i_incoming_tile_group_fits` | 输入 | `[1:0]` | 窗口及当前通道起点满足输入描述符列范围 |
| `i_last_output_col_q` | 输入 | `[15:0]` | 输出末列的保存值 |
| `i_last_kernel_col_q` | 输入 | `[15:0]` | 卷积核末列的保存值 |
| `i_cache_rsp_data` | 输入 | `[p_cache_read_width-1:0]` | 当前缓存返回的数据字 |
| `i_pred_enabled` | 输入 | `1` | 后续访问位置预测已启用 |
| `i_groups_q` | 输入 | `[31:0]` | 保存的通道组数量 |
| `i_geometry_tile` | 输入 | `1` | 当前分块采用几何访问方式 |
| `i_incoming_tap_wrap` | 输入 | `1` | 输入描述符在卷积核列方向回绕 |
| `i_bound_sum` | 输入 | `[p_coord_w-1:0]；数组 [7]` | 各候选输入坐标的边界和值 |
| `i_bound_valid` | 输入 | `[6:0]` | 各候选坐标处于图像边界内 |
| `i_skip_bound_valid` | 输入 | `[2:0]` | 跳核候选坐标处于图像边界内 |
| `i_window_padding` | 输入 | `[2:0]` | 保存窗口的三个移动候选需要填充 |
| `i_row_wrap_dx` | 输入 | `[32:0]` | 输出行回绕的水平坐标增量 |
| `i_tap_wrap_dx` | 输入 | `[32:0]` | 卷积核回绕的水平坐标增量 |
| `i_tap_wrap_pixels` | 输入 | `[32:0]` | 卷积核回绕的像素增量 |
| `i_row_step_bytes` | 输入 | `[31:0]` | 相邻输出列的字节步长 |
| `i_tap_step_bytes` | 输入 | `[31:0]` | 相邻核列的字节步长 |
| `i_row_wrap_bytes` | 输入 | `[31:0]` | 输出列回绕的字节步长 |
| `i_tap_wrap_bytes` | 输入 | `[31:0]` | 核列回绕的字节步长 |
| `i_tap_pair_dx` | 输入 | `[p_coord_w-1:0]` | 相邻核行之间的水平坐标增量 |
| `i_tap_pair_pixels` | 输入 | `[31:0]` | 相邻核行之间的像素增量 |
| `i_tap_pair_bytes` | 输入 | `[31:0]` | 相邻核行之间的字节步长 |
| `i_row_base_valid` | 输入 | `1` | 当前输出行的起点上下文有效 |
| `i_coordinate_address_valid` | 输入 | `1` | 当前坐标对应的字节地址有效 |
| `i_row_base_ix` | 输入 | `[p_coord_w-1:0]` | 当前输出行起点的输入水平坐标 |
| `i_row_base_iy` | 输入 | `[p_coord_w-1:0]` | 当前输出行起点的输入垂直坐标 |
| `i_row_base_pixel` | 输入 | `[31:0]` | 当前输出行起点的像素位置 |
| `i_row_base_addr` | 输入 | `[31:0]` | 当前输出行起点的字节地址 |
| `i_row_wrap` | 输入 | `1` | 当前输出列即将回绕 |
| `i_next_row_padding` | 输入 | `1` | 下一输出行起点需要填充 |
| `i_row_next_o_equal` | 输入 | `1` | 下一输出列是输出末列 |
| `i_next_row_ix` | 输入 | `[p_coord_w-1:0]` | 下一输出行起点的输入水平坐标 |
| `i_next_row_iy` | 输入 | `[p_coord_w-1:0]` | 下一输出行起点的输入垂直坐标 |
| `i_next_row_pixel` | 输入 | `[31:0]` | 下一输出行起点的像素位置 |
| `i_next_row_addr` | 输入 | `[31:0]` | 下一输出行起点的字节地址 |
| `i_tile_ready_context` | 输入 | `1` | 当前运行上下文允许接收描述符 |
| `o_tile_rows_in_range` | 输出 | `1` | 输入描述符的全部行处于空间范围内 |
| `o_tile_q_before_end` | 输出 | `1` | 输入累加起点小于累加长度 |
| `o_window_group_remaining_q` | 输出 | `[16:0]` | 保存窗口起点的剩余通道数 |
| `o_incoming_next_tile_fast` | 输出 | `1` | 输入描述符可直接继承下一空间分块位置 |
| `o_incoming_next_position_fast` | 输出 | `1` | 输入描述符可复用下一空间窗口 |
| `o_incoming_skip_tap` | 输出 | `1` | 输入描述符跳过一个卷积核位置 |
| `o_window_next_x` | 输出 | `[15:0]` | 保存窗口的输出列坐标 |
| `o_window_next_y` | 输出 | `[15:0]` | 保存窗口的输出行坐标 |
| `o_window_next_ch` | 输出 | `[15:0]` | 保存窗口的组内起始通道 |
| `o_incoming_fast` | 输出 | `1` | 输入描述符可复用已准备的位置上下文 |
| `o_incoming_padding` | 输出 | `1` | 输入描述符的首个位置需要填充 |
| `o_incoming_ch` | 输出 | `[31:0]` | 输入描述符的组内起始通道 |
| `o_incoming_ky` | 输出 | `[31:0]` | 输入描述符的卷积核行 |
| `o_incoming_kx` | 输出 | `[31:0]` | 输入描述符的卷积核列 |
| `o_incoming_addr` | 输出 | `[31:0]` | 输入描述符的首个字节地址 |
| `o_incoming_ix` | 输出 | `[p_coord_w-1:0]` | 输入描述符的输入水平坐标 |
| `o_incoming_iy` | 输出 | `[p_coord_w-1:0]` | 输入描述符的输入垂直坐标 |
| `o_incoming_pixel` | 输出 | `[31:0]` | 输入描述符的首个像素位置 |
| `o_incoming_pixel_candidates` | 输出 | `[9:0] [31:0]` | 十种输入像素位置候选 |
| `o_incoming_address_candidates` | 输出 | `[9:0] [31:0]` | 十种输入字节地址候选 |
| `o_incoming_group_candidates` | 输出 | `[9:0] [31:0]` | 十种输入通道组地址候选 |
| `o_incoming_kernel_x_candidates` | 输出 | `[9:0] [15:0]` | 十种输入卷积核列候选 |
| `o_incoming_y_candidates` | 输出 | `[9:0] [p_coord_w-1:0]` | 十种输入垂直坐标候选 |
| `o_incoming_pixel_select` | 输出 | `[9:0]` | 输入位置候选的独热选择 |
| `o_incoming_word_o_equal` | 输出 | `1` | 输入位置命中保存的数据字标签 |
| `o_incoming_live_word_o_equal` | 输出 | `1` | 输入位置命中运行数据字标签 |
| `o_channel_accept_fire` | 输出 | `1` | 当前周期接受快速描述符的通道状态 |
| `o_committing_tile_packed` | 输出 | `[p_prepared_tile_width-1:0]` | 当前提交的完整描述符字段 |
| `o_tile_prepared_valid` | 输出 | `1` | 待提交描述符已经保存 |
| `o_tile_commit` | 输出 | `1` | 当前周期提交一个描述符 |
| `o_committing_saved_word_hit` | 输出 | `1` | 提交描述符命中其保存的数据字 |
| `o_committing_live_word_hit` | 输出 | `1` | 提交描述符命中当前返回的数据字 |
| `o_committing_padding` | 输出 | `1` | 当前提交项的首位置需要填充 |
| `o_descriptor_padding` | 输出 | `1` | 提交描述符当前输入位置需要填充 |
| `o_descriptor_word_data_q` | 输出 | `[p_cache_read_width-1:0]` | 提交描述符保存的数据字内容 |
| `o_next_row_word_match` | 输出 | `[1:0]` | 下一行与保存字及运行字的标签匹配 |
| `o_next_row_saved_match` | 输出 | `1` | 下一行与原保存字标签的独立匹配结果 |
| `o_incoming_word_candidates` | 输出 | `[9:0] [1:0]` | 十个描述符来源与保存字及运行字的匹配结果 |
| `o_incoming_advanced_word_match` | 输出 | `[1:0]` | 窗口分块及跳核候选的数据字匹配 |
| `o_kernel_decode_column` | 输出 | `[15:0]` | 按卷积核宽度掩码解出的核列 |
| `o_kernel_decode_last` | 输出 | `1` | 解出的核列为卷积核末列 |

## 描述符接收、等待与提交示例

下图取 `p_register_descriptor=1`、`p_parallel_commit=0`，假设配置和复位已完成、`i_error=0`、`i_state=STREAM`。上游在 `i_tile_ready=0` 时保持 `i_tile_valid` 和 `i_tile_p0`；两者在时钟上升沿同时为高时接收描述符。准备项在随后周期保持有效，`i_tile_finish` 为高时组合产生 `o_tile_commit`，提交边沿之后准备项有效位清除。

![描述符接收、等待与提交](../figures/conv/descriptor-handshake.png)

[WaveJSON 源文件](../figures/conv/descriptor-handshake.json5) · [SVG](../figures/conv/descriptor-handshake.svg) · [离线交互页面](../figures/conv/descriptor-handshake.html)
