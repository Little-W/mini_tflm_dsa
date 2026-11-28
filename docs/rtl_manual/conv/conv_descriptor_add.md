# `conv_descriptor_add`

[卷积模块总览](../conv.md)

## 功能与时序

`i_a`、`i_b` 和 `o_sum` 均为 `p_width` 位，`i_carry` 为输入进位，输出定宽模加结果。

时序：组合。

## 实例层次

![conv_descriptor_add 实例层次](../figures/conv/hierarchy/conv_descriptor_add.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_add.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/commit/conv_descriptor_add.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_a` | 输入 | `[p_width-1:0]` | 第一个定宽操作数 |
| `i_b` | 输入 | `[p_width-1:0]` | 第二个定宽操作数 |
| `i_carry` | 输入 | `1` | 最低位输入进位 |
| `o_sum` | 输出 | `[p_width-1:0]` | 保留完整位宽的模加法结果 |
