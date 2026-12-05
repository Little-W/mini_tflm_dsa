# 预取

## `conv_im2col_prefetch`

源文件：[`conv_im2col_prefetch.sv`](../../../rtl/npu/conv/im2col/prefetch/conv_im2col_prefetch.sv)。此模块在正式缓存请求接收后，分阶段计算后续像素位置、输入通道及预取字节地址，并输出对应的缓存索引和通道分段编号。各位置的定义及完整计算例子见[窗口缓存说明](../design/window-cache-reuse.md)。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_clk` | 输入 | 1 位，预取工作时钟。 |
| `i_rst_n` | 输入 | 1 位，低有效异步复位。 |
| `i_cfg_valid` | 输入 | 1 位，新配置有效。 |
| `i_cfg_ready` | 输入 | 1 位，前端可接收新配置。 |
| `i_tile_rows` | 输入 | `p_rw` 位，描述符输出位置行数。 |
| `i_tile_cols` | 输入 | `p_rw` 位，描述符累加列数。 |
| `i_c` | 输入 | `$bits(conv_cfg_t)` 位，当前卷积配置。 |
| `i_rows_q` | 输入 | `p_tile_count_w` 位，保存的有效行数。 |
| `i_cols_q` | 输入 | `p_tile_count_w` 位，保存的有效列数。 |
| `i_ky_q` | 输入 | 16 位，当前核行。 |
| `i_ky0_q` | 输入 | 16 位，描述符起始核行。 |
| `i_ox` | 输入 | 32 位，当前输出列。 |
| `i_oy` | 输入 | 32 位，当前输出行。 |
| `i_kx` | 输入 | 32 位，当前核列。 |
| `i_ch` | 输入 | 32 位，当前组内通道。 |
| `i_kx0` | 输入 | 32 位，描述符起始核列。 |
| `i_ch0` | 输入 | 32 位，描述符起始通道。 |
| `i_ix` | 输入 | `p_coord_w` 位有符号数，当前输入列。 |
| `i_iy` | 输入 | `p_coord_w` 位有符号数，当前输入行。 |
| `i_request_stream_context` | 输入 | 1 位，使用连续流扫描上下文。 |
| `i_request_row_context` | 输入 | 1 位，使用已保存行上下文。 |
| `i_incoming_context` | 输入 | 1 位，输入描述符快速上下文有效。 |
| `i_incoming_next_tile_fast` | 输入 | 1 位，可复用下一分块上下文。 |
| `i_incoming_next_position_fast` | 输入 | 1 位，可复用下一输出位置上下文。 |
| `i_window_next_x` | 输入 | 16 位，准备好的下一窗口输出列。 |
| `i_cache_port_valid` | 输入 | 1 位，需求缓存请求有效。 |
| `i_cache_req_addr` | 输入 | 32 位，需求读取地址。 |
| `i_cache_port_ready` | 输入 | 1 位，缓存可接收需求请求。 |
| `i_request_addr_q` | 输入 | 32 位，保存的需求地址。 |
| `i_request_index_q` | 输入 | 32 位，保存的需求窗口索引。 |
| `i_request_epoch_q` | 输入 | 32 位，已保存正式请求的通道分段编号。 |
| `i_short_pixel_q` | 输入 | 1 位，已保存短像素模式。 |
| `i_retire_last_row_q` | 输入 | 16 位，窗口回收的末行索引。 |
| `i_second_last_row_q` | 输入 | 16 位，倒数第二行索引。 |
| `i_last_output_col_q` | 输入 | 16 位，最后输出列坐标。 |
| `i_second_last_col_q` | 输入 | 16 位，倒数第二输出列坐标。 |
| `i_request_index_valid_q` | 输入 | 1 位，保存的需求索引有效。 |
| `i_incoming_ch` | 输入 | 32 位，输入描述符组内通道。 |
| `i_incoming_ky` | 输入 | 32 位，输入描述符核行。 |
| `i_incoming_kx` | 输入 | 32 位，输入描述符核列。 |
| `i_incoming_ix` | 输入 | `p_coord_w` 位有符号数，输入描述符输入列。 |
| `i_req_index` | 输入 | 32 位，当前请求索引。 |
| `i_req_epoch` | 输入 | 32 位，当前请求的通道分段编号。 |
| `i_retirement_result` | 输入 | `2 × 32` 位，需求与预取退役位置。 |
| `i_req_index_valid` | 输入 | 1 位，当前请求索引有效。 |
| `i_window_index_shift_q` | 输入 | 5 位，窗口索引缩放量。 |
| `i_pf_step_base` | 输入 | 32 位，预取扫描基础步长。 |
| `i_fragment_image_fits` | 输入 | 1 位，预取行片段未超出输入图像范围。 |
| `i_request_y` | 输入 | `p_coord_w` 位有符号数，请求输入行。 |
| `i_request_output_y` | 输入 | 32 位，请求输出行。 |
| `i_epoch_o_sum` | 输入 | `5 × 32` 位，五种请求来源的通道偏移和值，尚未按元素字节数和缓存行大小换算。 |
| `i_stream_channel_full` | 输入 | 32 位，连续流完整通道位置。 |
| `i_row_pair_dx` | 输入 | 33 位有符号数，相邻输出位置输入列步进。 |
| `i_row_wrap_dx` | 输入 | 33 位有符号数，输出换行输入列修正。 |
| `i_tap_wrap_dx` | 输入 | 33 位有符号数，核换行输入列修正。 |
| `i_row_wrap` | 输入 | 1 位，当前输出位置需要换行。 |
| `i_next_row_ix` | 输入 | `p_coord_w` 位有符号数，下一输出行起点输入列。 |
| `i_prefetch_address_sum` | 输入 | 32 位，共享加法器得到的预取地址。 |
| `i_prefetch_byte_offset` | 输入 | 32 位，预取相对输入基址的偏移。 |
| `i_prefetch_pixel_sum` | 输入 | 32 位，预取像素线性索引。 |
| `i_shared_channel_product` | 输入 | `2 × 48` 位，共享通道乘积。 |
| `o_pf_valid` | 输出 | 1 位，完整预取地址与请求信息有效。 |
| `o_pf_addr` | 输出 | 32 位，预取字节地址。 |
| `o_pf_index` | 输出 | 32 位，预取窗口索引。 |
| `o_pf_epoch` | 输出 | 32 位，预取数据的通道分段编号。 |
| `o_pf_index_valid` | 输出 | 1 位，预取窗口索引有效。 |
| `o_prefetch_phase` | 输出 | 4 位，预取准备阶段。 |
| `o_pf_address_term` | 输出 | 32 位，保存的地址加法偏移项。 |
| `o_pfa_y` | 输出 | `p_coord_w` 位有符号数，接收时保存的输入行。 |
| `o_pfa_channel` | 输出 | 32 位，接收时保存的通道。 |
| `o_pf0_x` | 输出 | 32 位，预测输入列。 |
| `o_pf0_y` | 输出 | 32 位，预测输入行。 |
| `o_pf1_pixel` | 输出 | 32 位，预测位置线性像素索引。 |
| `o_pf1_channel` | 输出 | 32 位，地址形成阶段的预取通道。 |
| `o_pf1_retire` | 输出 | 32 位，预取退役位置。 |
| `o_pf1_ref_addr` | 输出 | 32 位，触发预取的需求地址。 |
| `o_pf1_ref_index` | 输出 | 32 位，触发预取的需求索引。 |
| `o_pf1_ref_epoch` | 输出 | 32 位，触发预取的正式请求的通道分段编号。 |
| `o_pf1_ref_retire` | 输出 | 32 位，触发预取的需求退役位置。 |
| `o_pf1_ref_index_valid` | 输出 | 1 位，保存的需求索引有效。 |
| `o_pf1_fragment` | 输出 | 1 位，采用核行片段预取。 |
| `o_pf1_coordinate_valid` | 输出 | 1 位，保存的预取坐标有效。 |

阶段 0 接收使能预取的需求请求后保存上下文，随后每个上升沿依次推进至阶段 12；配置握手优先清除阶段和待提供有效位。阶段 1 保存位移准备值，阶段 2 保存预测模式和步长，阶段 4 保存预测坐标及通道，阶段 6 保存像素与范围检查结果，阶段 8、9 保存地址项，阶段 10 保存地址，阶段 11 生成候选有效位，阶段 12 组合输出 `o_pf_valid`，下一个上升沿返回阶段 0。片段模式可使用引用地址和索引；普通预测要求坐标有效且预测地址与引用地址不在同一缓存行。接口没有预取接收就绪输入，阶段 12 的有效期由内部阶段推进决定。除阶段和有效位外，数据寄存器没有复位。

![预取阶段推进](../figures/conv-request/prefetch-phase-flow.png)

图中阶段之间按时钟上升沿推进，阶段 0 的请求接收和上下文保存发生在同一上升沿；阶段 5 和 7 只推进阶段号。复位或配置接收会清除阶段和候选有效位。阶段 11 在片段模式下允许候选；其他情况要求预测坐标有效，且预测地址与引用地址处于不同缓存行。阶段 12 后返回阶段 0。可编辑图源：[`prefetch-phase-flow.drawio`](../figures/conv-request/prefetch-phase-flow.drawio)。
