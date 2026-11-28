# `conv_history_wrap_select`

[卷积模块总览](../conv.md)

## 功能与时序

组合 `i_width_nonzero`、末列与回绕目标比较、位置先后关系，输出 `o_wrap`。

时序：组合。

## 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/conv_history_wrap_select.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_width_nonzero` | 输入 | `1` | 输出图像宽度非零 |
| `i_sum_last_equal` | 输入 | `1` | 步进后的坐标等于历史末列坐标 |
| `i_last_after` | 输入 | `1` | 当前比较结果位于历史末列之后 |
| `i_sum_wrap_equal` | 输入 | `1` | 步进后的坐标等于回绕目标坐标 |
| `i_last_col_high` | 输入 | `1` | 历史末列位于当前低位块的上方 |
| `i_wrap_after` | 输入 | `1` | 当前比较结果位于回绕目标之后 |
| `o_wrap` | 输出 | `1` | 本次位置步进需要回绕 |
