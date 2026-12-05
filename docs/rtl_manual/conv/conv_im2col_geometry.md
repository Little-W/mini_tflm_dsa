# `conv_im2col_geometry`

NHWC 表示按批次、高度、宽度、通道排列张量数据，同一像素的各通道连续存放。`epoch` 是通道偏移按缓存行大小换算出的分段编号；短像素模式取 0。输入行、输出行、像素编号及缓存位置的定义见[窗口缓存说明](../design/window-cache-reuse.md)。

[卷积模块总览](../conv.md)

## 功能与时序

![卷积几何模块的坐标和地址计算](../figures/conv/im2col-geometry.png)

图中展示坐标候选和通道地址两条计算路径。图源：[im2col-geometry.drawio](../figures/conv/im2col-geometry.drawio)。

该模块检查卷积配置，并准备坐标、通道范围、窗口回收和缓存索引。`i_cfg_valid`、`i_cfg_ready` 与 `i_cfg` 提供配置接收条件和配置内容；`i_p0`、`i_q0`、当前输出和卷积核坐标及地址上下文用于计算当前与候选位置。`o_cfg_ok`、`o_cfg_input_bytes`、`o_cfg_red` 和 `o_cfg_positions` 给出配置检查及几何结果；`o_channel_addr`、`o_p_fast_valid`、`o_p_fast_x`、`o_p_fast_y` 和 `o_request_retire` 提供运行地址、快速解码与回收信息。`i_clk`、`i_rst_n` 控制内部寄存器；配置准备阶段由 `o_cfg_prepare_phase` 指示。



`i_state` 指定当前运行状态；在 `ADDRESS_BASE` 状态的上升沿，通道索引按 `i_c.input_s16` 转成字节偏移并保存，随后与组基地址相加。配置准备的地址步长阶段为 3 时，模块在上升沿保存范围端点和跨段标志，供后续候选坐标范围检查使用。

## 坐标与地址计算

![p、q 解码与 NHWC 字节地址示例](../figures/conv/coordinate-example-flow.png)

图源：[Draw.io](../figures/conv/coordinate-example-flow.drawio) · [SVG](../figures/conv/coordinate-example-flow.svg)。

`p` 按 `output_w` 分解为输出行和列；`q` 按 `group_c` 和 `kernel_w` 分解为组内通道、核行和核列。有效输入坐标由输出坐标、步长、核坐标、膨胀率和上方及左侧填充共同决定。有效坐标按 NHWC 排列计算像素索引，叠加组偏移和组内通道后，按 `input_s16` 选择每元素 1 或 2 字节；地址运算保留 RTL 的 32 位结果。图中的 `p=3, q=5` 与[前端示例](conv_im2col_frontend.md#输入图像与展开矩阵)使用相同配置。

具体地，`oy=p/output_w`、`ox=p%output_w`；令 `tap=q/group_c`，则 `ch=q%group_c`、`ky=tap/kernel_w`、`kx=tap%kernel_w`。输入坐标为 `iy=oy*stride_h+ky*dilation_h-pad_top`、`ix=ox*stride_w+kx*dilation_w-pad_left`。有效坐标的字节地址为 `input_base+((iy*input_w+ix)*input_c+group_offset+ch)*元素字节数`。

## 实例层次

![conv_im2col_geometry 实例层次](../figures/conv/hierarchy/conv_im2col_geometry.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_im2col_geometry.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/conv_im2col_geometry.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_clk` | 输入 | `1` | 回绕状态寄存器的工作时钟。 |
| `i_rst_n` | 输入 | `1` | 低有效异步复位。 |
| `i_cfg_valid` | 输入 | `1` | 新卷积配置有效。 |
| `i_cfg_ready` | 输入 | `1` | 新卷积配置可被接收。 |
| `i_cfg` | 输入 | `$bits(conv_im2col_pkg::conv_cfg_t)` | 待接收的卷积配置。 |
| `i_state` | 输入 | `$bits(conv_im2col_frontend_pkg::st_t)` | 当前运行状态。 |
| `i_c` | 输入 | `$bits(conv_im2col_pkg::conv_cfg_t)` | 已保存的卷积配置。 |
| `i_p0` | 输入 | `[31:0]` | 分块起始输出位置。 |
| `i_q0` | 输入 | `[31:0]` | 分块起始累加位置。 |
| `i_tap0` | 输入 | `[31:0]` | 分块初始卷积核位置。 |
| `i_ox_q` | 输入 | `[15:0]` | 当前输出列坐标。 |
| `i_oy_q` | 输入 | `[15:0]` | 当前输出行坐标。 |
| `i_ky_q` | 输入 | `[15:0]` | 当前卷积核行坐标。 |
| `i_kx_q` | 输入 | `[15:0]` | 当前卷积核列坐标。 |
| `i_ch_q` | 输入 | `[15:0]` | 当前通道的十六位索引。 |
| `i_kx0_q` | 输入 | `[15:0]` | 分块初始卷积核列。 |
| `i_ch0_q` | 输入 | `[15:0]` | 分块的初始通道索引。 |
| `i_ch` | 输入 | `[31:0]` | 当前通道的扩展索引。 |
| `i_ix` | 输入 | `[p_coord_w-1:0]` | 当前输入列坐标。 |
| `i_iy` | 输入 | `[p_coord_w-1:0]` | 当前输入行坐标。 |
| `i_pixel_index` | 输入 | `[31:0]` | 当前输入像素的线性索引。 |
| `i_coordinate_product_q` | 输入 | `[3:0] [31:0]` | 坐标生成阶段保存的四个乘积。 |
| `i_coordinate_sum_q` | 输入 | `[1:0] [32:0]` | 坐标生成阶段保存的列、行加法结果。 |
| `i_coordinate_borrow_q` | 输入 | `[1:0]` | 坐标减去填充值时的列、行借位。 |
| `i_channel_product` | 输入 | `[31:0]` | 已保存的像素通道乘积。 |
| `i_group_base_addr` | 输入 | `[31:0]` | 当前输入像素的通道组起始地址。 |
| `i_tap_group_base` | 输入 | `[31:0]` | 当前卷积核位置的通道组地址。 |
| `i_row_group_base` | 输入 | `[31:0]` | 当前输出行起点的通道组地址。 |
| `i_addr` | 输入 | `[31:0]` | 当前请求的字节地址。 |
| `i_saved_word_addr` | 输入 | `[31:0]` | 运行寄存器保存的数据字地址 |
| `i_chunk_count` | 输入 | `[p_chunk_count_w-1:0]` | 当前输出传输包含的列数。 |
| `i_chunk_selected` | 输入 | `[p_lanes:0]` | 当前传输列数的并行选择位。 |
| `i_decode_index` | 输入 | `[31:0]` | 通用除法解码的当前计数。 |
| `i_decode_outer` | 输入 | `[31:0]` | 通用除法解码得到的商。 |
| `i_decode_inner` | 输入 | `[31:0]` | 通用除法解码得到的余数。 |
| `i_incoming_next_position_fast` | 输入 | `1` | 输入描述符复用下一输出位置。 |
| `i_window_next_ch` | 输入 | `[15:0]` | 下一窗口位置的初始通道索引。 |
| `i_request_y_q` | 输入 | `[15:0]` | 已保存请求的输入行坐标。 |
| `i_p_cache_valid` | 输入 | `[3:0]` | 四个输出位置历史项的有效位。 |
| `i_last_p_valid` | 输入 | `1` | 最近输出位置历史项有效。 |
| `i_last_p` | 输入 | `[31:0]` | 最近一次解码的输出位置。 |
| `i_last_p_overflow_q` | 输入 | `1` | 最近输出位置的上界计算产生进位。 |
| `i_last_y` | 输入 | `[15:0]` | 历史输出位置的行坐标。 |
| `i_last_x` | 输入 | `[15:0]` | 历史输出位置的列坐标。 |
| `i_incoming_pixel` | 输入 | `[31:0]` | 已准备描述符的像素索引。 |
| `i_prefetch_phase` | 输入 | `[3:0]` | 预取地址生成的当前阶段。 |
| `i_pf_address_term` | 输入 | `[31:0]` | 预取地址生成需要累加的地址分量。 |
| `i_pfa_y` | 输入 | `[p_coord_w-1:0]` | 待计算预取位置的输入行坐标。 |
| `i_pfa_channel` | 输入 | `[31:0]` | 待计算预取位置的通道索引。 |
| `i_pf0_x` | 输入 | `[31:0]` | 预取第一阶段的输入列坐标。 |
| `i_pf0_y` | 输入 | `[31:0]` | 预取第一阶段的输入行坐标。 |
| `i_pf1_pixel` | 输入 | `[31:0]` | 预取第二阶段的线性像素索引。 |
| `i_pf1_channel` | 输入 | `[31:0]` | 预取第二阶段的通道索引。 |
| `i_request_y` | 输入 | `[p_coord_w-1:0]` | 当前请求的输入行坐标。 |
| `i_address_step_phase` | 输入 | `[1:0]` | 地址步长准备阶段。 |
| `i_row_wrap_dx` | 输入 | `[32:0]` | 输出位置换行的有符号输入列位移。 |
| `i_tap_wrap_dx` | 输入 | `[32:0]` | 卷积核换行的有符号输入列位移。 |
| `i_row_wrap_pixels` | 输入 | `[32:0]` | 输出位置换行的有符号像素位移。 |
| `i_tap_wrap_pixels` | 输入 | `[32:0]` | 卷积核换行的有符号像素位移。 |
| `i_row_step_bytes` | 输入 | `[31:0]` | 相邻输出位置沿列推进的字节数。 |
| `i_tap_step_bytes` | 输入 | `[31:0]` | 相邻卷积核位置沿列推进的字节数。 |
| `i_row_wrap_bytes` | 输入 | `[31:0]` | 输出位置换行的字节位移。 |
| `i_tap_wrap_bytes` | 输入 | `[31:0]` | 卷积核换行的字节位移。 |
| `i_row_base_ix` | 输入 | `[p_coord_w-1:0]` | 当前输出行起点的输入列坐标。 |
| `i_row_base_iy` | 输入 | `[p_coord_w-1:0]` | 当前输出行起点的输入行坐标。 |
| `i_row_base_pixel` | 输入 | `[31:0]` | 当前输出行起点的线性像素索引。 |
| `i_row_base_addr` | 输入 | `[31:0]` | 当前输出行起点的字节地址。 |
| `i_row_wrap_q` | 输入 | `1` | 已保存的输出位置换行标志。 |
| `i_tap_wrap_q` | 输入 | `1` | 已保存的卷积核换行标志。 |
| `i_committing_tile_packed` | 输入 | `[p_prepared_tile_width-1:0]` | 待接收分块的完整准备数据。 |
| `i_tile_commit` | 输入 | `1` | 当前周期接收描述符。 |
| `o_cfg_ok` | 输出 | `1` | 配置检查通过。 |
| `o_cfg_basic_valid` | 输出 | `1` | 新配置的基本参数有效。 |
| `o_cfg_prepare_phase` | 输出 | `[2:0]` | 配置计算和检查阶段。 |
| `o_cfg_input_bytes` | 输出 | `[63:0]` | 计算得到的输入张量字节数。 |
| `o_cfg_red` | 输出 | `[31:0]` | 计算得到的累加长度。 |
| `o_cfg_positions` | 输出 | `[31:0]` | 计算得到的输出位置总数。 |
| `o_last_group_channel_q` | 输出 | `[15:0]` | 通道组内最后一个有效通道索引。 |
| `o_group_nonzero_q` | 输出 | `1` | 配置中的每组通道数非零。 |
| `o_channel_addr` | 输出 | `[31:0]` | 当前输入位置的完整通道字节地址。 |
| `o_next_row_group_base` | 输出 | `[31:0]` | 下一输出行的通道组地址。 |
| `o_decode_end_o_equal` | 输出 | `[2:0]` | 三种除法解码对应的行末比较结果。 |
| `o_short_pixel_q` | 输出 | `1` | 短像素模式下按窗口粒度缩放像素索引。 |
| `o_retire_last_row_q` | 输出 | `[15:0]` | 窗口回收判断使用的最后输出行索引。 |
| `o_second_last_row_q` | 输出 | `[15:0]` | 倒数第二个输出行索引。 |
| `o_last_output_col_q` | 输出 | `[15:0]` | 最后一个输出列索引。 |
| `o_second_last_col_q` | 输出 | `[15:0]` | 倒数第二个输出列索引。 |
| `o_last_kernel_col_q` | 输出 | `[15:0]` | 最后一个卷积核列索引。 |
| `o_kernel_width_valid_q` | 输出 | `1` | 配置中的卷积核宽度非零。 |
| `o_history_limit_carry` | 输出 | `1` | 历史位置上界低位运算产生进位。 |
| `o_p_fast_valid` | 输出 | `1` | 输出位置快速解码结果有效。 |
| `o_p_fast_wrap` | 输出 | `1` | 历史快速解码得到的输出换行标志。 |
| `o_p_fast_y` | 输出 | `[31:0]` | 历史快速解码得到的输出行坐标。 |
| `o_p_fast_x` | 输出 | `[31:0]` | 历史快速解码得到的输出列坐标。 |
| `o_p_cache_select` | 输出 | `[1:0]` | 需要保存的输出位置历史项。 |
| `o_request_retire` | 输出 | `[31:0]` | 当前请求对应的窗口回收位置。 |
| `o_retirement_result` | 输出 | `[1:0] [31:0]` | 当前请求和预取请求的窗口回收位置。 |
| `o_window_index_valid_q` | 输出 | `1` | 窗口索引满足缓存配置的使用条件。 |
| `o_window_index_shift_q` | 输出 | `[4:0]` | 窗口索引的右移位数。 |
| `o_pf_step_base` | 输出 | `[31:0]` | 预取跨度计算的最小像素步长。 |
| `o_current_q_div3` | 输出 | `[4:0]` | 当前累加位置除以三的商。 |
| `o_current_q_remainder` | 输出 | `[15:0]` | 当前累加位置除以三的余数。 |
| `o_incoming_req_index` | 输出 | `[31:0]` | 描述符来源的完整窗口索引。 |
| `o_incoming_req_epoch` | 输出 | `[31:0]` | 输入描述符对应的通道分段编号。 |
| `o_epoch_o_sum` | 输出 | `[4:0] [31:0]` | 不同请求来源的通道偏移累加结果。 |
| `o_stream_channel_full` | 输出 | `[31:0]` | 流式推进后的完整通道索引。 |
| `o_bound_sum` | 输出 | `[p_coord_w-1:0]；数组 [7]` | 七种候选坐标的边界计算结果。 |
| `o_bound_valid` | 输出 | `[6:0]` | 七种候选坐标对应的范围有效位。 |
| `o_skip_bound_valid` | 输出 | `[2:0]` | 跨分组位置对应的范围有效位。 |
| `o_window_padding` | 输出 | `[2:0]` | 三个窗口位置对应的填充标志。 |
| `o_next_word_o_equal` | 输出 | `1` | 下一读取位置到达缓存字边界。 |
| `o_next_saved_word_equal` | 输出 | `1` | 下一核位置与原保存字标签相同 |
| `o_tap_pair_dx` | 输出 | `[p_coord_w-1:0]` | 相邻核位置对的有符号输入列位移。 |
| `o_tap_pair_pixels` | 输出 | `[31:0]` | 相邻核位置对的像素位移。 |
| `o_tap_pair_bytes` | 输出 | `[31:0]` | 相邻核位置对的字节位移。 |
| `o_row_wrap` | 输出 | `1` | 输出位置沿列推进时换行。 |
| `o_tap_wrap` | 输出 | `1` | 卷积核位置沿列推进时换行。 |
| `o_next_row_padding` | 输出 | `1` | 下一输出行起点使用填充值。 |
| `o_next_tap_padding` | 输出 | `1` | 下一卷积核位置使用填充值。 |
| `o_tap_next_o_equal` | 输出 | `1` | 推进后的卷积核列到达最后一列。 |
| `o_row_next_o_equal` | 输出 | `1` | 推进后的输出列到达最后一列。 |
| `o_next_row_ix` | 输出 | `[p_coord_w-1:0]` | 下一输出行起点的输入列坐标。 |
| `o_next_row_iy` | 输出 | `[p_coord_w-1:0]` | 下一输出行起点的输入行坐标。 |
| `o_next_tap_ix` | 输出 | `[p_coord_w-1:0]` | 下一卷积核位置的输入列坐标。 |
| `o_next_tap_iy` | 输出 | `[p_coord_w-1:0]` | 下一卷积核位置的输入行坐标。 |
| `o_next_row_pixel` | 输出 | `[31:0]` | 下一输出行起点的线性像素索引。 |
| `o_next_tap_pixel` | 输出 | `[31:0]` | 下一卷积核位置的线性像素索引。 |
| `o_next_row_addr` | 输出 | `[31:0]` | 下一输出行起点的字节地址。 |
| `o_next_tap_addr` | 输出 | `[31:0]` | 下一卷积核位置的输入地址。 |
| `o_cfg_output_last` | 输出 | `1` | 初始输出列位于新配置的最后一列。 |
| `o_cfg_kernel_last` | 输出 | `1` | 初始卷积核列位于新配置的最后一列。 |
| `o_cfg_incoming_kernel_last` | 输出 | `1` | 描述符初始核列位于新配置的最后一列。 |
| `o_group_shape_o_valid` | 输出 | `1` | 每组通道数支持位移解码。 |
| `o_kernel_shape_o_valid` | 输出 | `1` | 卷积核宽度支持位移解码。 |
| `o_group_width_shift` | 输出 | `[4:0]` | 每组通道数对应的二进制位移量。 |
| `o_kernel_width_shift` | 输出 | `[4:0]` | 卷积核宽度对应的二进制位移量。 |
| `o_k_decode_value` | 输出 | `[5:0]` | 三列卷积核的行列解码结果。 |
| `o_coordinate_product_sum` | 输出 | `[1:0] [32:0]` | 坐标乘积相加后的列、行结果。 |
| `o_coordinate_low_difference` | 输出 | `[1:0] [16:0]` | 坐标低位减去填充值的结果和借位。 |
| `o_coordinate_padded_x` | 输出 | `[p_coord_w-1:0]` | 减去左侧填充量后的输入列坐标。 |
| `o_coordinate_padded_y` | 输出 | `[p_coord_w-1:0]` | 减去顶部填充量后的输入行坐标。 |
| `o_group_address_sum` | 输出 | `[31:0]` | 通道乘积加输入起始地址的结果。 |
| `o_prefetch_address_sum` | 输出 | `[31:0]` | 预取输入起始地址与通道乘积之和。 |
| `o_prefetch_byte_offset` | 输出 | `[31:0]` | 预取通道和像素形成的字节偏移。 |
| `o_prefetch_pixel_sum` | 输出 | `[31:0]` | 预取行乘积与列坐标之和。 |
| `o_shared_coordinate_product` | 输出 | `[3:0] [31:0]` | 共享乘法器返回的四项坐标乘积。 |
| `o_shared_channel_product` | 输出 | `[1:0] [47:0]` | 共享乘法器返回的两项通道乘积。 |
