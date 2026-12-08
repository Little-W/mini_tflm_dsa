# im2col 流世代计数辅助模块

[返回卷积模块索引](index.md)

本页汇总 `rtl/npu/conv/im2col/geometry/stream_epoch` 下用于流世代（epoch）递增与进位计算的组合辅助子模块。

## 包含模块

- [`conv_stream_epoch_sum`](#conv_stream_epoch_sum)
- [`conv_stream_epoch_carry_bit`](#conv_stream_epoch_carry_bit)
- [`conv_stream_epoch_increment`](#conv_stream_epoch_increment)
- [`conv_stream_epoch_low_carry`](#conv_stream_epoch_low_carry)

## `conv_stream_epoch_sum`

[卷积模块总览](../conv.md)

![通道索引的低位与高位计算](../figures/conv/channel-sum-flow.png)

图源：[Draw.io](../figures/conv/channel-sum-flow.drawio) · [SVG](../figures/conv/channel-sum-flow.svg)。

### 功能与时序

输入 16 位组偏移、18 位通道和 `p_lanes+1` 位步长选择，输出 18 位组偏移、通道与选中步长的和值 `o_sum`。

时序：组合，内部并行计算低段进位和高段候选。

### 实例层次

![conv_stream_epoch_sum 实例层次](../figures/conv/hierarchy/conv_stream_epoch_sum.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_stream_epoch_sum.drawio)

### 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/stream_epoch/conv_stream_epoch_sum.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_offset` | 输入 | `[15:0]` | 配置中保存的通道组起始偏移 |
| `i_channel` | 输入 | `[17:0]` | 当前完整通道坐标的低十八位 |
| `i_selected` | 输入 | `[p_lanes:0]` | 各传输步长的选择位 |
| `o_sum` | 输出 | `[17:0]` | 已选择的通道组偏移与步长和值 |

## `conv_stream_epoch_carry_bit`

[卷积模块总览](../conv.md)

### 功能与时序

对 `p_width` 位 `i_low` 结合参数 `p_step`、`p_carry` 判断指定进位区间，输出 `o_selected`。

时序：组合。

### 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/stream_epoch/conv_stream_epoch_carry_bit.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_low` | 输入 | `[p_width-1:0]` | 两个低段操作数相加后的完整结果 |
| `o_selected` | 输出 | `1` | 当前和值加入步长后产生指定进位 |

## `conv_stream_epoch_increment`

[卷积模块总览](../conv.md)

### 功能与时序

对 `p_width` 位 `i_value` 按参数 `p_increment` 加一或加二，输出同宽 `o_value`。

时序：组合。

### 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/stream_epoch/conv_stream_epoch_increment.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_value` | 输入 | `[p_width-1:0]` | 尚未加入低段进位的高位通道索引 |
| `o_value` | 输出 | `[p_width-1:0]` | 加入固定进位后的完整高段结果 |

## `conv_stream_epoch_low_carry`

[卷积模块总览](../conv.md)

### 功能与时序

输入 `p_width` 位 `i_a`、`i_b`，输出两数相加的最高进位 `o_carry`。

时序：组合。

### 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/stream_epoch/conv_stream_epoch_low_carry.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_a` | 输入 | `[p_width-1:0]` | 组偏移的低位部分 |
| `i_b` | 输入 | `[p_width-1:0]` | 通道坐标的低位部分 |
| `o_carry` | 输出 | `1` | 两个低位部分相加的最高进位 |
