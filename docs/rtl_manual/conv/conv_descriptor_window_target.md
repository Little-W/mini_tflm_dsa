# `conv_descriptor_window_target`

[卷积模块总览](../conv.md)

## 功能与时序

输入 32 位待准备和已保存的累加起点、33 位 `i_step`、32 位 `i_target`，输出完整目标比较结果 `o_equal`。

时序：`i_write` 有效时在 `i_clk` 上升沿保存 33 位准备目标，其后组合比较。

## 实例层次

![conv_descriptor_window_target 实例层次](../figures/conv/hierarchy/conv_descriptor_window_target.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_window_target.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/range/conv_descriptor_window_target.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_clk` | 输入 | `1` | 前端工作时钟 |
| `i_write` | 输入 | `1` | 当前边沿保存下一窗口的起点和目标 |
| `i_preparing_reduction` | 输入 | `[31:0]` | 正在准备的窗口累加起点 |
| `i_saved_reduction` | 输入 | `[31:0]` | 已保存窗口的累加起点 |
| `i_step` | 输入 | `[32:0]` | 同一配置内固定的有符号模步长 |
| `i_target` | 输入 | `[31:0]` | 当前描述符请求的完整累加位置索引 |
| `o_equal` | 输出 | `1` | 当前描述符与准备目标的完整三十三位比较结果 |
