# `conv_descriptor_word_span`

[卷积模块总览](../conv.md)

## 功能与时序

输入 `i_offset[p_word_shift-1:0]` 和 32 位 `i_bytes`，检查定宽和是否不超过读取字节数 `1 << p_word_shift`，输出 `o_inside`。当 `0 < p_word_shift < 32` 时，任一输入含 X 或 Z 均输出 X；其他参数分支直接使用 32 位加法和比较。

时序：组合。

## 实例层次

![conv_descriptor_word_span 实例层次](../figures/conv/hierarchy/conv_descriptor_word_span.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_word_span.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/address/conv_descriptor_word_span.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_offset` | 输入 | `[p_word_shift-1:0]` | 首地址在读取字内的字节偏移 |
| `i_bytes` | 输入 | `[31:0]` | 描述符当前行的完整字节数 |
| `o_inside` | 输出 | `1` | 偏移与字节数相加后的值不超过读取字大小 |

当 `0 < p_word_shift < 32` 时，任一输入含 X 或 Z 均使 `o_inside` 为 X；其他参数分支直接使用 32 位加法和比较。
