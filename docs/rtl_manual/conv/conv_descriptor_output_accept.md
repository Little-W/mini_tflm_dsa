# `conv_descriptor_output_accept`

[卷积模块总览](../conv.md)

## 功能与时序

`o_accept = i_enabled && (i_idle || (i_write_ready && i_chunk_end && i_output))`。

时序：组合。

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/admission/conv_descriptor_output_accept.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_enabled` | 输入 | `1` | 当前描述符类别允许接收或提交 |
| `i_idle` | 输入 | `1` | 空闲阶段允许直接执行 |
| `i_write_ready` | 输入 | `1` | 下游允许接收当前输出 |
| `i_chunk_end` | 输入 | `1` | 当前输出位于描述符最后一列 |
| `i_output` | 输入 | `1` | 当前输出类型及末行条件满足 |
| `o_accept` | 输出 | `1` | 本类别完整的接收或提交许可 |
