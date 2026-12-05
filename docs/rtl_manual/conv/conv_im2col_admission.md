# `conv_im2col_admission`

[卷积模块总览](../conv.md)

![描述符接收许可的主要计算路径](../figures/conv/descriptor-admission.png)

[Draw.io 图源](../figures/conv/descriptor-admission.drawio)

## 功能与时序

根据 3 位 `i_config_phase`、2 位 `i_address_phase`、5 位 `i_pending`、4 位 `i_current`、3 位 `i_word_source` 及配置、输出和响应条件，计算 `o_admission_ready`、`o_ready_context`、`o_ready`、`o_commit`。内部例化 `u_static_ready`、`u_phase_context` 和 `u_admission`。

时序：组合；`p_register_descriptor` 改变运行接收策略。

## 实例层次

![conv_im2col_admission 实例层次](../figures/conv/hierarchy/conv_im2col_admission.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_im2col_admission.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/admission/conv_im2col_admission.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_config_phase` | 输入 | `[2:0]` | 配置参数计算阶段 |
| `i_address_phase` | 输入 | `[1:0]` | 地址步长准备阶段 |
| `i_configured` | 输入 | `1` | 当前卷积配置已经保存 |
| `i_error` | 输入 | `1` | 当前任务存在错误 |
| `i_pending` | 输入 | `[4:0]` | 预测计算、预测配置及缓存配置的等待状态 |
| `i_current` | 输入 | `[3:0]` | 当前状态的空闲、保存字、填充和缓存等待标志 |
| `i_check` | 输入 | `1` | 当前周期检查已经提交的描述符 |
| `i_read_pending` | 输入 | `1` | 描述符首字请求正在等待返回 |
| `i_word_source` | 输入 | `[2:0]` | 第一个数据字是否需要填充、是否命中保存字以及是否命中运行字 |
| `i_write_ready` | 输入 | `1` | 下游能够接收当前输出 |
| `i_row_last` | 输入 | `1` | 当前输出行为描述符最后一行 |
| `i_chunk_end` | 输入 | `1` | 当前输出完成描述符最后一列 |
| `i_prepared_valid` | 输入 | `1` | 准备槽保存有效描述符 |
| `i_fast` | 输入 | `1` | 输入描述符可以复用已保存的坐标 |
| `i_configure` | 输入 | `1` | 当前周期接收新的卷积配置 |
| `i_success` | 输入 | `1` | 当前缓存响应成功 |
| `i_failure` | 输入 | `1` | 当前缓存响应报告错误 |
| `o_admission_ready` | 输出 | `1` | 配置及后台状态允许接收描述符且本周期未接收新配置 |
| `o_ready_context` | 输出 | `1` | 当前运行上下文允许接收描述符 |
| `o_ready` | 输出 | `1` | 当前周期可以接收描述符 |
| `o_commit` | 输出 | `1` | 当前周期可以提交准备槽中的描述符 |
