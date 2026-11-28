# `conv_descriptor_word_status`

[卷积模块总览](../conv.md)

## 功能与时序

比较目标标签与保存字、运行字和当前响应标签，输出保存字命中、运行字命中与填充状态；当前响应有效时优先用于运行字比较。

时序：`i_write` 有效的 `i_clk` 上升沿保存输出。

## 实例层次

![conv_descriptor_word_status 实例层次](../figures/conv/hierarchy/conv_descriptor_word_status.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_word_status.drawio)

## 逐信号接口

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
