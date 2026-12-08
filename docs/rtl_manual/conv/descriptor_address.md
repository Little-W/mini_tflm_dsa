# im2col 描述符地址与读取状态

[返回卷积模块索引](index.md)

本页汇总 `rtl/npu/conv/im2col/descriptor/address` 下用于描述符地址计算、读取状态推进及字跨度判定的子模块。

## 包含模块

- [`conv_descriptor_addresses`](#conv_descriptor_addresses)
- [`conv_descriptor_read_state`](#conv_descriptor_read_state)
- [`conv_descriptor_word_span`](#conv_descriptor_word_span)
- [`conv_descriptor_word_status`](#conv_descriptor_word_status)

## `conv_descriptor_addresses`

[卷积模块总览](../conv.md)

### 功能与时序

以 32 位行、窗口和数据字地址及步长计算 `o_candidate_address[6:0][1:0][31:0]`，并给出 10 组各 2 位的 `o_word_candidates` 与若干命中标志；`p_word_shift` 决定字标签低位截取。

时序：组合；候选计算由参数选择。

### 实例层次

![conv_descriptor_addresses 实例层次](../figures/conv/hierarchy/conv_descriptor_addresses.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_addresses.drawio)

### 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/address/conv_descriptor_addresses.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_word_addr` | 输入 | `[31:0]` | 运行寄存器保存的数据字地址 |
| `i_word_forward` | 输入 | `1` | 检查周期使用当前描述符首地址对应的数据字 |
| `i_addr` | 输入 | `[31:0]` | 当前运行通道地址 |
| `i_row_base_addr` | 输入 | `[31:0]` | 当前输出行的字节基址 |
| `i_row_group_base` | 输入 | `[31:0]` | 当前输出行的通道组基址 |
| `i_window_addr` | 输入 | `[31:0]` | 已保存窗口的字节基址 |
| `i_window_group_base` | 输入 | `[31:0]` | 已保存窗口的通道组基址 |
| `i_tap_step_bytes` | 输入 | `[31:0]` | 相邻核列的字节步长 |
| `i_tap_wrap_bytes` | 输入 | `[31:0]` | 核列回绕的字节步长 |
| `i_tap_pair_bytes` | 输入 | `[31:0]` | 相邻核行之间的字节步长 |
| `i_row_step_bytes` | 输入 | `[31:0]` | 相邻输出列的字节步长 |
| `i_row_wrap_bytes` | 输入 | `[31:0]` | 输出列回绕的字节步长 |
| `i_next_row_addr` | 输入 | `[31:0]` | 下一输出行的字节地址 |
| `i_kx0_q` | 输入 | `[15:0]` | 当前描述符的卷积核列 |
| `i_row_wrap` | 输入 | `1` | 当前输出行在列方向回绕 |
| `i_incoming_tap_wrap` | 输入 | `1` | 待接收描述符在核列方向回绕 |
| `i_q_equal` | 输入 | `1` | 待接收累加位置与当前描述符相同 |
| `i_position_previous_row` | 输入 | `1` | 窗口复用前一卷积核行 |
| `i_position_forward_tap` | 输入 | `1` | 窗口复用后一卷积核列 |
| `i_position_backward_tap` | 输入 | `1` | 窗口复用前一卷积核列 |
| `i_next_position_fast` | 输入 | `1` | 待接收描述符复用下一空间窗口 |
| `i_next_tile_fast` | 输入 | `1` | 待接收描述符紧随当前空间分块 |
| `o_candidate_address` | 输出 | `[6:0] [1:0] [31:0]` | 七种候选的字节地址和通道组地址 |
| `o_incoming_word_equal` | 输出 | `1` | 待接收描述符命中保存的数据字 |
| `o_incoming_live_word_equal` | 输出 | `1` | 待接收描述符命中当前运行数据字 |
| `o_next_row_word_match` | 输出 | `[1:0]` | 下一行与保存字及运行字的匹配结果 |
| `o_next_row_saved_match` | 输出 | `1` | 下一行与运行寄存器内原保存字标签的匹配结果 |
| `o_word_candidates` | 输出 | `[9:0] [1:0]` | 十个来源与保存字及运行字分别匹配的结果 |
| `o_incoming_advanced_word_match` | 输出 | `[1:0]` | 窗口分块及跳核候选的数据字匹配结果 |

## `conv_descriptor_read_state`

[卷积模块总览](../conv.md)

![描述符首字状态中的范围和标签比较](../figures/conv/descriptor-read-state.png)

[Draw.io 图源](../figures/conv/descriptor-read-state.drawio)

### 功能与时序

模块保存 32 位 `i_incoming_address` 的字标签、由 32 位 `i_columns` 计算的字节数，以及是否为单行、是否使用窄通道和是否命中的检查结果；输出 `[31:p_word_shift]` 的 `o_prepared_tag`、准备与运行项的等待读取标志、是否可以在一个数据字内完成的标志，以及取消请求信号。

时序上，`i_accept` 保存地址上下文，`i_commit` 转移等待读取状态，而 `i_response_consumed` 则清除运行等待；此外，`i_configure` 或 `i_error` 会清除等待状态，`i_rst_n` 执行异步复位。标签比较方面，模块不再单独保存前一请求标签并调用 `conv_descriptor_match`，而是在 `i_request_write` 边沿将 `i_capture_tag` 与 `o_prepared_tag` 按 4 位分组比较并寄存各组结果，随后通过按位与合并形成 `o_request_cancel`。

### 实例层次

![conv_descriptor_read_state 实例层次](../figures/conv/hierarchy/conv_descriptor_read_state.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_read_state.drawio)

### 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/address/conv_descriptor_read_state.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_clk` | 输入 | `1` | 状态寄存器时钟 |
| `i_rst_n` | 输入 | `1` | 低有效异步复位 |
| `i_configure` | 输入 | `1` | 接收新卷积配置并清除读取状态 |
| `i_error` | 输入 | `1` | 当前任务错误并清除读取状态 |
| `i_accept` | 输入 | `1` | 接收新的准备描述符 |
| `i_commit` | 输入 | `1` | 准备描述符转入运行项 |
| `i_read_fire` | 输入 | `1` | 新描述符的首字候选进入请求寄存器 |
| `i_response_consumed` | 输入 | `1` | 当前运行项已经消费缓存响应 |
| `i_prepared_valid` | 输入 | `1` | 当前存在尚未提交的准备描述符 |
| `i_request_write` | 输入 | `1` | 请求寄存器本周期保存新候选 |
| `i_request_pending` | 输入 | `1` | 请求寄存器内存在有效候选 |
| `i_capture_tag` | 输入 | `[31:p_word_shift]` | 本周期选中的请求地址标签 |
| `i_incoming_address` | 输入 | `[31:0]` | 待接收描述符的完整首地址 |
| `i_columns` | 输入 | `[31:0]` | 待接收描述符的有效列数 |
| `i_one_row` | 输入 | `1` | 待接收描述符只有一行 |
| `i_narrow` | 输入 | `1` | 待接收描述符限制输出通道数量 |
| `i_input_s16` | 输入 | `1` | 输入样本占两个字节 |
| `i_fast` | 输入 | `1` | 待接收描述符的快速上下文有效 |
| `i_padding` | 输入 | `1` | 待接收描述符的首位置需要填充 |
| `i_group_fits` | 输入 | `1` | 待接收描述符的列数处于当前通道组内 |
| `i_word_hit` | 输入 | `1` | 待接收描述符命中运行数据字或当前响应 |
| `o_prepared_pending` | 输出 | `1` | 准备项首字已经提交读取候选 |
| `o_active_pending` | 输出 | `1` | 运行项正在等待其首字响应 |
| `o_prepared_tag` | 输出 | `[31:p_word_shift]` | 准备项实际首地址的数据字标签 |
| `o_prepared_word_ready` | 输出 | `1` | 准备项可以复用已存在的数据字 |
| `o_single_word` | 输出 | `1` | 准备项可在一个输出拍和一个数据字内完成 |
| `o_request_cancel` | 输出 | `1` | 当前请求复用前一准备项的数据字 |

## `conv_descriptor_word_span`

[卷积模块总览](../conv.md)

### 功能与时序

输入 `i_offset[p_word_shift-1:0]` 和 32 位 `i_bytes`，检查定宽和是否不超过读取字节数 `1 << p_word_shift`，输出 `o_inside`。当 `0 < p_word_shift < 32` 时，任一输入含 X 或 Z 均输出 X；其他参数分支直接使用 32 位加法和比较。

时序：组合。

### 实例层次

![conv_descriptor_word_span 实例层次](../figures/conv/hierarchy/conv_descriptor_word_span.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_word_span.drawio)

### 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/address/conv_descriptor_word_span.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_offset` | 输入 | `[p_word_shift-1:0]` | 首地址在读取字内的字节偏移 |
| `i_bytes` | 输入 | `[31:0]` | 描述符当前行的完整字节数 |
| `o_inside` | 输出 | `1` | 偏移与字节数相加后的值不超过读取字大小 |

当 `0 < p_word_shift < 32` 时，任一输入含 X 或 Z 均使 `o_inside` 为 X；其他参数分支直接使用 32 位加法和比较。

## `conv_descriptor_word_status`

[卷积模块总览](../conv.md)

### 功能与时序

比较目标标签与保存字、运行字和当前响应标签，输出保存字命中、运行字命中与填充状态；当前响应有效时优先用于运行字比较。

时序：`i_write` 有效的 `i_clk` 上升沿保存输出。

### 实例层次

![conv_descriptor_word_status 实例层次](../figures/conv/hierarchy/conv_descriptor_word_status.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_word_status.drawio)

### 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/address/conv_descriptor_word_status.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_clk` | 输入 | `1` | 描述符状态寄存器时钟 |
| `i_write` | 输入 | `1` | 本周期提交有效的快速描述符 |
| `i_target_tag` | 输入 | `[p_tag_width-1:0]` | 准备项实际首地址的数据字标签 |
| `i_saved_tag` | 输入 | `[p_tag_width-1:0]` | 准备项随身保存的数据字标签 |
| `i_saved_valid` | 输入 | `1` | 准备项保存的数据字有效 |
| `i_live_tag` | 输入 | `[p_tag_width-1:0]` | 当前运行数据字的标签 |
| `i_live_valid` | 输入 | `1` | 当前运行数据字有效 |
| `i_response_tag` | 输入 | `[p_tag_width-1:0]` | 本周期接收响应对应的数据字标签 |
| `i_response_valid` | 输入 | `1` | 本周期响应将写入运行数据字 |
| `i_padding` | 输入 | `1` | 准备项首个输入位置需要填充 |
| `o_saved_hit` | 输出 | `1` | 首地址命中随描述符保存的数据字 |
| `o_live_hit` | 输出 | `1` | 首地址命中检查周期可见的运行数据字 |
| `o_padding` | 输出 | `1` | 检查周期的填充状态 |
