# `conv_descriptor_addresses`

[卷积模块总览](../conv.md)

## 功能与时序

以 32 位行、窗口和数据字地址及步长计算 `o_candidate_address[6:0][1:0][31:0]`，并给出 10 组各 2 位的 `o_word_candidates` 与若干命中标志；`p_word_shift` 决定字标签低位截取。

时序：组合；候选计算由参数选择。

## 实例层次

![conv_descriptor_addresses 实例层次](../figures/conv/hierarchy/conv_descriptor_addresses.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_addresses.drawio)

## 逐信号接口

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
| `i_q_equal` | 输入 | `1` | 待接收归约位置与当前描述符相同 |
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
