# `conv_group_base_address`

[卷积模块总览](../conv.md)

## 功能与时序

将输入基址、像素通道乘积和组内元素偏移按 `i_input_s16` 转换为字节地址并相加，输出 32 位组基址。

时序：组合逻辑。

## 实例层次

![conv_group_base_address 实例层次](../figures/conv/hierarchy/conv_group_base_address.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_group_base_address.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/conv_group_base_address.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_input_base` | 输入 | `[31:0]` | 输入张量的字节基址 |
| `i_channel_product` | 输入 | `[31:0]` | 当前像素与通道数量的模乘积 |
| `i_group_offset` | 输入 | `[15:0]` | 当前通道组的元素偏移 |
| `i_input_s16` | 输入 | `1` | 每个输入元素占用两个字节 |
| `o_address` | 输出 | `[31:0]` | 按三十二位地址范围回绕的组基址 |
