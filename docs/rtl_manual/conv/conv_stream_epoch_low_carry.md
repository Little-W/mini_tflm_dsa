# `conv_stream_epoch_low_carry`

[卷积模块总览](../conv.md)

## 功能与时序

输入 `p_width` 位 `i_a`、`i_b`，输出两数相加的最高进位 `o_carry`。

时序：组合。

## 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/stream_epoch/conv_stream_epoch_low_carry.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_a` | 输入 | `[p_width-1:0]` | 组偏移的低位部分 |
| `i_b` | 输入 | `[p_width-1:0]` | 通道坐标的低位部分 |
| `o_carry` | 输出 | `1` | 两个低位部分相加的最高进位 |
