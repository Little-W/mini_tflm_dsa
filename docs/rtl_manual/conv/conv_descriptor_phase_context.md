# `conv_descriptor_phase_context`

[卷积模块总览](../conv.md)

## 功能与时序

用 4 位 `i_current`、3 位 `i_word_source` 和检查、等待、写就绪、末行条件生成 3 位 `o_base`、`o_commit`、`o_unready_base`、`o_unready_commit` 及 `o_early`。

时序：组合。

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/admission/conv_descriptor_phase_context.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_current` | 输入 | `[3:0]` | 当前状态的空闲、保存字、填充和缓存等待四位 |
| `i_check` | 输入 | `1` | 当前周期检查已经提交的描述符 |
| `i_read_pending` | 输入 | `1` | 描述符首字请求正在等待返回 |
| `i_word_source` | 输入 | `[2:0]` | 描述符第一个数据字是否需要填充、是否命中保存字以及是否命中运行字 |
| `i_write_ready` | 输入 | `1` | 下游能够接收当前输出 |
| `i_row_last` | 输入 | `1` | 当前输出行为描述符最后一行 |
| `o_base` | 输出 | `[2:0]` | 空闲、保存字和缓存响应三类输出阶段的前置条件 |
| `o_commit` | 输出 | `[2:0]` | 空闲、保存字和缓存响应三类提交的阶段条件 |
| `o_early` | 输出 | `1` | 当前运行项处于保存字、填充或缓存等待阶段 |
| `o_unready_base` | 输出 | `[2:0]` | 独立于下游接收能力的三类阶段候选 |
| `o_unready_commit` | 输出 | `[2:0]` | 独立于下游接收能力的三类提交候选 |
