# `conv_descriptor_group_fits`

[卷积模块总览](../conv.md)

## 功能与时序

输入 16 位 `i_channel`、`i_group`、`p_low_width` 位 `i_columns` 和 3 位 `i_high_relation`，输出列范围是否适合通道组的 `o_fits`。

时序：组合；`p_saved_high` 控制是否使用保存的高位关系。

## 实例层次

![conv_descriptor_group_fits 实例层次](../figures/conv/hierarchy/conv_descriptor_group_fits.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_group_fits.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/range/bounds/conv_descriptor_group_fits.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_channel` | 输入 | `[15:0]` | 当前分块的组内起始通道 |
| `i_group` | 输入 | `[15:0]` | 当前配置的组内通道数 |
| `i_columns` | 输入 | `[p_low_width-1:0]` | 当前分块实际保存的列数 |
| `i_high_relation` | 输入 | `[2:0]` | 已保存的高段加一相等、相等、小于标志 |
| `o_fits` | 输出 | `1` | 当前列范围满足完整模减法的余量条件 |
