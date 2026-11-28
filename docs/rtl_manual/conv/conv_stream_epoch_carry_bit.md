# `conv_stream_epoch_carry_bit`

[卷积模块总览](../conv.md)

## 功能与时序

对 `p_width` 位 `i_low` 结合参数 `p_step`、`p_carry` 判断指定进位区间，输出 `o_selected`。

时序：组合。

## 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/stream_epoch/conv_stream_epoch_carry_bit.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_low` | 输入 | `[p_width-1:0]` | 两个低段操作数相加后的完整结果 |
| `o_selected` | 输出 | `1` | 当前和值加入步长后产生指定进位 |
