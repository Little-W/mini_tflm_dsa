# `conv_history_row_increment`

[卷积模块总览](../conv.md)

## 功能与时序

对 16 位 `i_row` 加一，输出 17 位 `o_row` 及最高进位 `o_carry`。

时序：组合。

## 实例层次

![conv_history_row_increment 实例层次](../figures/conv/hierarchy/conv_history_row_increment.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_history_row_increment.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/conv_history_row_increment.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_row` | 输入 | `[15:0]` | 已保存的十六位历史行坐标 |
| `o_row` | 输出 | `[16:0]` | 包含最高进位的相邻行坐标 |
| `o_carry` | 输出 | `1` | 十七位计算的最高输出进位 |
