# `conv_im2col_wrap_state`

[卷积模块总览](../conv.md)

![回绕状态逐位更新](../figures/conv/wrap-update-flow.png)

图源：[Draw.io](../figures/conv/wrap-update-flow.drawio) · [SVG](../figures/conv/wrap-update-flow.svg)。

## 功能与时序

从 6 位 `i_row_candidate`、9 位 `i_tap_candidate` 及配置、描述符、流状态生成 3 位 `o_wrap`；内部 `u_wrap_update` 选择写入和值。

时序：`rst_n` 异步复位；配置、提交或流推进等条件决定各位在 `clk` 上升沿更新。图示一个寄存位的写入选择，`wrap_write` 中对应的位为零时该寄存位保持原值。

## 实例层次

![conv_im2col_wrap_state 实例层次](../figures/conv/hierarchy/conv_im2col_wrap_state.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_im2col_wrap_state.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/conv_im2col_wrap_state.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 回绕状态寄存器的工作时钟。 |
| `rst_n` | 输入 | `1` | 低有效异步复位。 |
| `i_cfg_valid` | 输入 | `1` | 新卷积配置有效。 |
| `i_cfg_ready` | 输入 | `1` | 新卷积配置可被接收。 |
| `i_state` | 输入 | `$bits(conv_im2col_frontend_pkg::st_t)` | 当前运行状态。 |
| `i_tile_commit` | 输入 | `1` | 当前周期接收分块描述符。 |
| `i_descriptor_invalid` | 输入 | `1` | 待接收描述符参数无效。 |
| `i_descriptor_fast` | 输入 | `1` | 待接收描述符具有快速路径数据。 |
| `i_position_update` | 输入 | `1` | 待接收描述符需要更新输出位置。 |
| `i_stream_error` | 输入 | `1` | 当前运行请求返回错误。 |
| `i_stream_accept` | 输入 | `1` | 当前运行输出被接收。 |
| `i_chunk_end` | 输入 | `1` | 当前传输到达输出行末。 |
| `i_row_last` | 输入 | `1` | 当前输出行为分块最后一行。 |
| `i_past_active` | 输入 | `1` | 当前列已经越过有效输出范围。 |
| `i_active_after` | 输入 | `1` | 当前传输之后仍有有效输出列。 |
| `i_group_end` | 输入 | `1` | 当前传输到达通道组末尾。 |
| `i_row_wrap` | 输入 | `1` | 输出位置沿列推进时换行。 |
| `i_tap_wrap` | 输入 | `1` | 卷积核位置沿列推进时换行。 |
| `i_fast_position_valid` | 输入 | `1` | 输出位置快速解码结果有效。 |
| `i_decode_index` | 输入 | `[31:0]` | 通用除法解码的当前计数。 |
| `i_position` | 输入 | `[31:0]` | 分块起始输出位置。 |
| `i_tap` | 输入 | `[31:0]` | 分块初始卷积核位置。 |
| `i_kernel_shape_valid` | 输入 | `1` | 卷积核宽度支持位移解码。 |
| `i_kernel_width` | 输入 | `[15:0]` | 卷积核列数。 |
| `i_row_candidate` | 输入 | `[5:0]` | 配置、描述符和解码得到的输出行回绕候选。 |
| `i_tap_candidate` | 输入 | `[8:0]` | 配置、描述符和解码得到的卷积核回绕候选。 |
| `o_wrap` | 输出 | `[2:0]` | 输出行、当前核位置和初始核位置的回绕标志。 |
