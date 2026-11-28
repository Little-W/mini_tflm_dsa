# `conv_coordinate_step`

[卷积模块总览](../conv.md)

## 功能与时序

对 `i_base` 加上 `i_delta`，输出定宽 `o_sum`，并检查步进后的坐标是否位于 `[0, i_limit)`。

时序：组合逻辑。

## 逐信号接口

来源：`rtl/npu/conv/im2col/shared/conv_coordinate_step.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_base` | 输入 | `[p_width-1:0]` | 当前坐标的基值。 |
| `i_delta` | 输入 | `[p_width-1:0]` | 待加入坐标的定宽步进量。 |
| `i_limit` | 输入 | `[15:0]` | 有效坐标范围的右端尺寸。 |
| `o_sum` | 输出 | `[p_width-1:0]` | 步进后的完整定宽坐标。 |
| `o_valid` | 输出 | `1` | 步进坐标位于零到尺寸之间的左闭右开区间。 |
