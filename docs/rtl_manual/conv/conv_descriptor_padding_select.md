# `conv_descriptor_padding_select`

[卷积模块总览](../conv.md)

## 功能与时序

根据窗口上下文、位置匹配、下一分块、跳核和回绕条件，从 `i_padding` 选择 `o_padding`。

时序：组合逻辑。

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/commit/conv_descriptor_padding_select.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_window_context` | 输入 | `1` | 已保存空间窗口适用于输入描述符 |
| `i_position` | 输入 | `[3:0]` | 前一行、后退核列、前进核列和相同核位置的匹配结果 |
| `i_next_tile` | 输入 | `1` | 输入描述符采用下一空间分块的首位置 |
| `i_skip_tap` | 输入 | `1` | 输入描述符跳过一个卷积核位置 |
| `i_same_q` | 输入 | `1` | 输入描述符保持当前累加起点 |
| `i_tap_wrap` | 输入 | `1` | 卷积核列推进时需要换行 |
| `i_padding` | 输入 | `[8:0]` | 原位置、前进、换行、跳步、下一分块和四种窗口的填充结果 |
| `o_padding` | 输出 | `1` | 当前描述符首位置的填充结果 |
