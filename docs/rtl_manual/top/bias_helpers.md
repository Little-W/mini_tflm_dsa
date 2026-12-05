# 偏置控制辅助模块

下文的 WS 表示权重驻留数据流，IS 表示输入驻留数据流；偏置通道随两种数据流的输出顺序选择。

[返回 NPU 顶层索引](../top.md)

## 功能

下列模块均为组合逻辑，输入变化后经组合传播延迟产生输出。

| 模块 | 功能 |
| --- | --- |
| `npu_bias_address_zero` | 根据 WS/IS 通道检查控制器位宽内的 `i_base + 4*channel` 是否为零，并结合偏置可用、任务完成和可选输出容量条件生成 `o_issue`。 |
| `npu_bias_channel_match` | 比较 `i_target` 与 `i_a + 1` 的定宽结果，`o_qualified` 还要求 `i_eligible && i_mode_eligible`。 |
| `npu_bias_execution_address` | `i_base`、`i_channel` 生成 `o_address = i_base + (i_channel << 2)` 的低 32 位。 |
| `npu_bias_issue_optional` | 满足基本发送条件，并且偏置可用或当前步骤无须偏置时，产生 `o_qualified`。 |
| `npu_bias_issue_reduce` | 所有 `i_group_equal` 和两项发送条件同时有效时产生 `o_qualified`。 |
| `npu_bias_issue_select` | 合并三个 `i_candidates`，帧模式要求 `i_frame_incomplete`，直接模式要求 `!i_output_complete`；`p_late_output_capacity=1` 时还要求两个阻塞位均为零。 |
| `npu_bias_presence` | 帧模式依据基址、帧首末位置及地址零值生成 `o_present`；直接模式使用 `i_visible_base_nonzero`。`o_frame_phase` 选择首帧或末帧。 |

## 模块端口

类型、位宽、数组维度及默认输入值使用 RTL 原始表达式。

### `npu_bias_address_zero`

来源：[`npu_bias_address_zero.sv`](../../../rtl/npu/top/bias/npu_bias_address_zero.sv)。

| 方向 | 端口声明 | 含义 |
| --- | --- | --- |
| input | `wire logic [p_width-1:0] i_base` | 控制器可见的偏置字节基址 |
| input | `wire logic [31:0] i_ws_channel` | 权重驻留模式的输出列序号 |
| input | `wire logic [31:0] i_is_channel` | 输入驻留模式的输出行序号 |
| input | `wire logic i_is_mode` | 选择输入驻留模式对应的通道序号 |
| input | `wire logic i_issue_eligible = 1'b0` | 指示输入满足基本发送条件，容量可由末级独立检查 |
| input | `wire logic i_frame_mode = 1'b0` | 当前任务采用帧执行模式 |
| input | `wire logic i_base_nonzero = 1'b0` | 原始偏置基址在完整配置位宽内非零 |
| input | `wire logic i_frame_phase = 1'b0` | 当前帧位置要求读取偏置 |
| input | `wire logic i_visible_base_nonzero = 1'b0` | 直接执行偏置基址在控制器位宽内非零 |
| input | `wire logic i_bias_available = 1'b0` | 偏置数据有效或当前计算通过部分和回放继续 |
| input | `wire logic i_frame_incomplete = 1'b1` | 帧执行的计算、存储或输出尚未全部完成 |
| input | `wire logic i_output_complete = 1'b0` | 直接执行模式的输出已经完成 |
| input | `wire logic [1:0] i_output_blocked = 2'b0` | 两种输出格式在末级分别阻止新的计算组 |
| output | `logic o_zero` | 基址加通道字节偏移后的地址为零 |
| output | `logic o_issue` | 本周期满足全部输入发送条件 |

### `npu_bias_channel_match`

来源：[`npu_bias_channel_match.sv`](../../../rtl/npu/top/bias/npu_bias_channel_match.sv)。

| 方向 | 端口声明 | 含义 |
| --- | --- | --- |
| input | `wire logic [p_width-1:0] i_a` | 偏置基址字序号的按位反码 |
| input | `wire logic [p_width-1:0] i_target` | 当前数据流对应的通道序号 |
| input | `wire logic i_eligible` | 数据、部分和、控制状态和输出空间满足发送条件 |
| input | `wire logic i_mode_eligible` | 当前数据流及地址低位允许采用本通道比较 |
| output | `logic o_equal` | 通道序号等于输入值加一的定宽结果 |
| output | `logic o_qualified` | 通道比较相等且满足发送条件 |

### `npu_bias_execution_address`

来源：[`npu_bias_execution_address.sv`](../../../rtl/npu/top/bias/npu_bias_execution_address.sv)。

| 方向 | 端口声明 | 含义 |
| --- | --- | --- |
| input | `wire logic [p_base_width-1:0] i_base` | 当前偏置张量的首字节地址 |
| input | `wire logic [31:0] i_channel` | 当前执行的输出通道编号 |
| output | `logic [31:0] o_address` | 当前通道偏置元素的字节地址低三十二位 |

### `npu_bias_issue_optional`

来源：[`npu_bias_issue_optional.sv`](../../../rtl/npu/top/bias/npu_bias_issue_optional.sv)。

| 方向 | 端口声明 | 含义 |
| --- | --- | --- |
| input | `wire logic i_eligible` | 数据、部分和、状态和输出空间允许发送 |
| input | `wire logic i_frame_mode` | 当前采用帧执行模式 |
| input | `wire logic i_base_nonzero` | 完整配置位宽内的偏置基址非零 |
| input | `wire logic i_frame_phase` | 当前数据流和帧位置要求读取偏置 |
| input | `wire logic i_visible_base_nonzero` | 直接执行时控制器可见的偏置基址非零 |
| input | `wire logic i_bias_available` | 已有偏置数据或当前计算无需重新读取偏置 |
| output | `logic o_qualified` | 当前输入发送不需要等待通道地址检查 |

### `npu_bias_issue_reduce`

来源：[`npu_bias_issue_reduce.sv`](../../../rtl/npu/top/bias/npu_bias_issue_reduce.sv)。

| 方向 | 端口声明 | 含义 |
| --- | --- | --- |
| input | `wire logic [p_groups-1:0] i_group_equal` | 各相邻位比较分组均满足定宽加一关系 |
| input | `wire logic i_eligible` | 输入数据和计算控制已经允许发送 |
| input | `wire logic i_mode_eligible` | 本数据流与地址低位检查通过 |
| output | `logic o_qualified` | 本通道地址为零且满足全部发送条件 |

### `npu_bias_issue_select`

来源：[`npu_bias_issue_select.sv`](../../../rtl/npu/top/bias/npu_bias_issue_select.sv)。

| 方向 | 端口声明 | 含义 |
| --- | --- | --- |
| input | `wire logic [2:0] i_candidates` | 可直接发送及两种数据流的零地址发送候选 |
| input | `wire logic i_frame_mode` | 当前任务采用帧执行模式 |
| input | `wire logic i_frame_incomplete` | 当前帧尚未完成计算、部分和或输出处理 |
| input | `wire logic i_output_complete` | 直接执行任务的输出已经结束 |
| input | `wire logic [1:0] i_output_blocked = 2'b0` | 两种输出格式各自的容量阻塞条件 |
| output | `logic o_issue` | 本周期触发输入数据发送 |

### `npu_bias_presence`

来源：[`npu_bias_presence.sv`](../../../rtl/npu/top/bias/npu_bias_presence.sv)。

| 方向 | 端口声明 | 含义 |
| --- | --- | --- |
| input | `wire logic i_frame_mode` | 当前任务采用帧执行模式 |
| input | `wire logic i_base_nonzero` | 完整偏置基址非零 |
| input | `wire logic i_is_mode` | 当前任务采用输入驻留数据流 |
| input | `wire logic i_ws_final_bias` | 权重驻留模式在末帧应用偏置 |
| input | `wire logic i_frame_final` | 当前帧为累加维度的最后一帧 |
| input | `wire logic i_frame_init` | 当前帧为累加维度的第一帧 |
| input | `wire logic i_address_zero` | 当前通道偏置地址按控制器位宽回绕为零 |
| input | `wire logic i_visible_base_nonzero` | 控制器可见位宽内的直接执行偏置基址非零 |
| output | `logic o_present` | 当前执行步骤需要等待偏置数据 |
| output | `logic o_frame_phase` | 当前数据流与帧位置要求读取偏置 |
