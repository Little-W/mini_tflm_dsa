# `conv_stream_epoch_increment`

[卷积模块总览](../conv.md)

## 功能与时序

对 `p_width` 位 `i_value` 按参数 `p_increment` 加一或加二，输出同宽 `o_value`。

时序：组合。

## 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/stream_epoch/conv_stream_epoch_increment.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_value` | 输入 | `[p_width-1:0]` | 尚未加入低段进位的高位通道索引 |
| `o_value` | 输出 | `[p_width-1:0]` | 加入固定进位后的完整高段结果 |
