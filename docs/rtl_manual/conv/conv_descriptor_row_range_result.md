# `conv_descriptor_row_range_result`

[卷积模块总览](../conv.md)

## 功能与时序

合并 `i_high_before`、`i_high_equal`、`i_high_last`、`i_low_carry`、`i_low_within`，输出描述符全部行是否在范围内的 `o_within`。

时序：组合。

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/range/bounds/conv_descriptor_row_range_result.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_high_before` | 输入 | `1` | 位置高段小于上限高段 |
| `i_high_equal` | 输入 | `1` | 位置高段等于上限高段 |
| `i_high_last` | 输入 | `1` | 位置高段加一后等于上限高段 |
| `i_low_carry` | 输入 | `1` | 位置低段和行数相加的进位 |
| `i_low_within` | 输入 | `1` | 位置低段终点未超过上限低段 |
| `o_within` | 输出 | `1` | 描述符全部行处于位置范围内 |
