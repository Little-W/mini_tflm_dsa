# `conv_descriptor_run_admission`

[卷积模块总览](../conv.md)

## 功能与时序

合并静态许可、空闲或末次输出条件以及缓存成功、失败和快速复用条件，产生 `o_ready` 和 `o_commit`；例化 `u_ordinary`、`u_prepared`。

时序：组合；`p_register_descriptor` 控制准备槽策略。

## 实例层次

![conv_descriptor_run_admission 实例层次](../figures/conv/hierarchy/conv_descriptor_run_admission.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_run_admission.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/admission/conv_descriptor_run_admission.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_static_ready` | 输入 | `1` | 配置和准备阶段允许接收描述符 |
| `i_idle_context` | 输入 | `1` | 原始状态处于空闲阶段 |
| `i_saved_output` | 输入 | `1` | 保存字或填充阶段满足末行条件 |
| `i_response_output` | 输入 | `1` | 缓存响应阶段满足末行条件 |
| `i_early_output` | 输入 | `1` | 当前运行项处于可以提前准备的输出阶段 |
| `i_check` | 输入 | `1` | 原始状态正在检查已提交的描述符 |
| `i_write_ready` | 输入 | `1` | 下游允许接收当前输出 |
| `i_row_last` | 输入 | `1` | 当前输出行为描述符最后一行 |
| `i_chunk_end` | 输入 | `1` | 当前输出完成描述符最后一列 |
| `i_prepared_valid` | 输入 | `1` | 准备槽保存有效描述符 |
| `i_error` | 输入 | `1` | 当前任务存在错误并禁止提交 |
| `i_fast` | 输入 | `1` | 输入描述符可以复用已保存的坐标 |
| `i_configure` | 输入 | `1` | 当前周期接收新的卷积配置 |
| `i_success` | 输入 | `1` | 当前缓存响应成功 |
| `i_failure` | 输入 | `1` | 当前缓存响应报告错误 |
| `o_ready` | 输出 | `1` | 当前周期可接收一个描述符 |
| `o_commit` | 输出 | `1` | 当前周期可提交准备槽中的描述符 |
