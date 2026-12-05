# `conv_im2col_wrap_update_select`

[卷积模块总览](../conv.md)

## 功能与时序

在 4 组各 6 位 `i_candidate` 中依次处理配置、提交、描述符检查、错误、流接收及解码候选，输出 3 位 `o_write` 和 `o_value`。

时序：组合，按源码 `case` 顺序选择。

## 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/conv_im2col_wrap_update_select.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_configuration` | 输入 | `1` | 当前周期接收新配置。 |
| `i_commit` | 输入 | `1` | 当前周期接收描述符。 |
| `i_descriptor_check` | 输入 | `1` | 当前状态检查已保存描述符。 |
| `i_stream_error` | 输入 | `1` | 运行请求返回错误。 |
| `i_stream_accept` | 输入 | `1` | 当前运行输出被接收。 |
| `i_running` | 输入 | `1` | 当前状态属于数据输出阶段。 |
| `i_candidate` | 输入 | `[3:0] [5:0]` | 配置、描述符、输出推进和解码的写入与回绕候选。 |
| `o_write` | 输出 | `[2:0]` | 分别允许写入输出行、当前卷积核位置和初始卷积核位置。 |
| `o_value` | 输出 | `[2:0]` | 对应三个字段的回绕值。 |
