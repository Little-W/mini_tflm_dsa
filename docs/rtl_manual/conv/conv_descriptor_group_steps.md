# `conv_descriptor_group_steps`

[卷积模块总览](../conv.md)

## 功能与时序

输入 32 位 `i_reduction` 和 16 位 `i_group_channels`，分别输出增加一组和两组后的 33 位 `o_next_group`、`o_skip_group`。

时序：组合。

## 实例层次

![conv_descriptor_group_steps 实例层次](../figures/conv/hierarchy/conv_descriptor_group_steps.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_group_steps.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/commit/conv_descriptor_group_steps.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_reduction` | 输入 | `[31:0]` | 当前描述符的累加起点 |
| `i_group_channels` | 输入 | `[15:0]` | 每个通道组包含的通道数 |
| `o_next_group` | 输出 | `[32:0]` | 下一通道组的完整累加位置 |
| `o_skip_group` | 输出 | `[32:0]` | 跳过一个通道组的完整累加位置 |
