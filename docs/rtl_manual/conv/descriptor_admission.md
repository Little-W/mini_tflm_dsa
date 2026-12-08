# im2col 描述符准入与状态控制

[返回卷积模块索引](index.md)

本页汇总 `rtl/npu/conv/im2col/descriptor/admission` 下的运行准入、相位上下文、静态就绪与描述符状态子模块。

## 包含模块

- [`conv_im2col_admission`](#conv_im2col_admission)
- [`conv_im2col_descriptor_state`](#conv_im2col_descriptor_state)
- [`conv_descriptor_run_admission`](#conv_descriptor_run_admission)
- [`conv_descriptor_output_accept`](#conv_descriptor_output_accept)
- [`conv_descriptor_phase_context`](#conv_descriptor_phase_context)
- [`conv_descriptor_static_ready`](#conv_descriptor_static_ready)

## `conv_im2col_admission`

[卷积模块总览](../conv.md)

![描述符接收许可的主要计算路径](../figures/conv/descriptor-admission.png)

[Draw.io 图源](../figures/conv/descriptor-admission.drawio)

### 功能与时序

根据 3 位 `i_config_phase`、2 位 `i_address_phase`、5 位 `i_pending`、4 位 `i_current`、3 位 `i_word_source` 及配置、输出和响应条件，计算 `o_admission_ready`、`o_ready_context`、`o_ready`、`o_commit`。内部例化 `u_static_ready`、`u_phase_context` 和 `u_admission`。

时序：组合；`p_register_descriptor` 改变运行接收策略。

### 实例层次

![conv_im2col_admission 实例层次](../figures/conv/hierarchy/conv_im2col_admission.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_im2col_admission.drawio)

### 逐信号接口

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

## `conv_im2col_descriptor_state`

[卷积模块总览](../conv.md)

### 功能与时序

根据 `i_invalid`、`i_fast`、`i_padding`、`i_word_hit`、`i_cache_req_ready` 选择枚举 `o_state`；快速路径可选择检查、零填充、数据流、等待字或发起读取状态。

时序：组合；`p_register_descriptor` 影响状态选择。

### 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/admission/conv_im2col_descriptor_state.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_invalid` | 输入 | `1` | 描述符参数超出有效范围。 |
| `i_fast` | 输入 | `1` | 描述符具有已准备的快速路径数据。 |
| `i_padding` | 输入 | `1` | 描述符首个输出位置为填充。 |
| `i_word_hit` | 输入 | `1` | 描述符命中已保存或返回的缓存字。 |
| `i_cache_req_ready` | 输入 | `1` | 缓存请求能够被接收。 |
| `o_state` | 输出 | `$bits(conv_im2col_frontend_pkg::st_t)` | 描述符接收后的运行状态。 |

## `conv_descriptor_run_admission`

[卷积模块总览](../conv.md)

### 功能与时序

合并静态许可、空闲或末次输出条件以及缓存成功、失败和快速复用条件，产生 `o_ready` 和 `o_commit`；例化 `u_ordinary`、`u_prepared`。

时序：组合；`p_register_descriptor` 控制准备槽策略。

### 实例层次

![conv_descriptor_run_admission 实例层次](../figures/conv/hierarchy/conv_descriptor_run_admission.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_run_admission.drawio)

### 逐信号接口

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

## `conv_descriptor_output_accept`

[卷积模块总览](../conv.md)

### 功能与时序

`o_accept = i_enabled && (i_idle || (i_write_ready && i_chunk_end && i_output))`。

时序：组合。

### 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/admission/conv_descriptor_output_accept.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_enabled` | 输入 | `1` | 当前描述符类别允许接收或提交 |
| `i_idle` | 输入 | `1` | 空闲阶段允许直接执行 |
| `i_write_ready` | 输入 | `1` | 下游允许接收当前输出 |
| `i_chunk_end` | 输入 | `1` | 当前输出位于描述符最后一列 |
| `i_output` | 输入 | `1` | 当前输出类型及末行条件满足 |
| `o_accept` | 输出 | `1` | 本类别完整的接收或提交许可 |

## `conv_descriptor_phase_context`

[卷积模块总览](../conv.md)

### 功能与时序

用 4 位 `i_current`、3 位 `i_word_source` 和检查、等待、写就绪、末行条件生成 3 位 `o_base`、`o_commit`、`o_unready_base`、`o_unready_commit` 及 `o_early`。

时序：组合。

### 逐信号接口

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

## `conv_descriptor_static_ready`

[卷积模块总览](../conv.md)

### 功能与时序

配置阶段和地址阶段均为零、`i_configured` 有效且 `i_error` 与 5 位 `i_pending` 全零时输出 `o_ready`。

时序：组合。

### 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/admission/conv_descriptor_static_ready.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_config_phase` | 输入 | `[2:0]` | 配置参数计算阶段 |
| `i_address_phase` | 输入 | `[1:0]` | 地址步长准备阶段 |
| `i_configured` | 输入 | `1` | 当前卷积配置已经保存 |
| `i_error` | 输入 | `1` | 当前任务存在错误 |
| `i_pending` | 输入 | `[4:0]` | 预测计算、预测配置及缓存配置的五项等待状态 |
| `o_ready` | 输出 | `1` | 当前配置允许接收描述符 |
