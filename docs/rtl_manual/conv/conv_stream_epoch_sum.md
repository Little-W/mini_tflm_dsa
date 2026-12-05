# `conv_stream_epoch_sum`

[卷积模块总览](../conv.md)

![通道索引的低位与高位计算](../figures/conv/channel-sum-flow.png)

图源：[Draw.io](../figures/conv/channel-sum-flow.drawio) · [SVG](../figures/conv/channel-sum-flow.svg)。

## 功能与时序

输入 16 位组偏移、18 位通道和 `p_lanes+1` 位步长选择，输出 18 位组偏移、通道与选中步长的和值 `o_sum`。

时序：组合，内部并行计算低段进位和高段候选。

## 实例层次

![conv_stream_epoch_sum 实例层次](../figures/conv/hierarchy/conv_stream_epoch_sum.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_stream_epoch_sum.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/stream_epoch/conv_stream_epoch_sum.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_offset` | 输入 | `[15:0]` | 配置中保存的通道组起始偏移 |
| `i_channel` | 输入 | `[17:0]` | 当前完整通道坐标的低十八位 |
| `i_selected` | 输入 | `[p_lanes:0]` | 各传输步长的选择位 |
| `o_sum` | 输出 | `[17:0]` | 已选择的通道组偏移与步长和值 |
