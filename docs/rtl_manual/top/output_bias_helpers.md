# 输出偏置辅助模块

下文的 IS 表示输入驻留数据流，即计算时在阵列中保留输入。

[返回 NPU 顶层索引](../top.md)

## 功能

下列模块均为组合逻辑，输入变化后经组合传播延迟产生输出。

| 模块 | 功能 |
| --- | --- |
| `npu_output_bias_advance` | `i_base + i_rows` 按 `p_width` 位回绕得到 `o_sum`，并与 `i_bound` 比较产生 `o_less`、`o_equal`。 |
| `npu_output_bias_mask` | `o_mask` 为 `i_target - 1` 的 `p_width` 位结果；`o_zero` 指示输入为零。 |
| `npu_output_bias_row_select` | 初始化或 IS 模式下启动且未暂停时输出零，否则输出 `i_step`。上层在时钟上升沿保存此结果。 |

## 模块端口

类型、位宽、数组维度及默认输入值使用 RTL 原始表达式。

### `npu_output_bias_advance`

来源：[`npu_output_bias_advance.sv`](../../../rtl/npu/top/output_bias/npu_output_bias_advance.sv)。

| 方向 | 端口声明 | 含义 |
| --- | --- | --- |
| input | `wire logic [p_width-1:0] i_base` | 当前偏置分组的起始行号。 |
| input | `wire logic [p_count_width-1:0] i_rows` | 当前偏置分组需要推进的行数。 |
| input | `wire logic [p_width-1:0] i_bound` | 最后一个偏置分组的起始行号。 |
| output | `logic [p_width-1:0] o_sum` | 按地址位宽回绕的下一分组起始行号。 |
| output | `logic o_less` | 下一分组起始行号小于最后一组起始行号。 |
| output | `logic o_equal` | 下一分组起始行号等于最后一组起始行号。 |

### `npu_output_bias_mask`

来源：[`npu_output_bias_mask.sv`](../../../rtl/npu/top/output_bias/npu_output_bias_mask.sv)。

| 方向 | 端口声明 | 含义 |
| --- | --- | --- |
| input | `wire logic [p_width-1:0] i_target` | 需要比较的目标值 |
| output | `logic [p_width-1:0] o_mask` | 目标边界对应的连续低位掩码 |
| output | `logic o_zero` | 目标边界为零 |

### `npu_output_bias_row_select`

来源：[`npu_output_bias_row_select.sv`](../../../rtl/npu/top/output_bias/npu_output_bias_row_select.sv)。

| 方向 | 端口声明 | 含义 |
| --- | --- | --- |
| input | `wire logic [p_width-1:0] i_step` | 已完成保持、递增和行尾回绕选择的索引。 |
| input | `wire logic i_init` | 当前周期初始化偏置分组。 |
| input | `wire logic i_mode` | 当前任务使用输入驻留计算模式。 |
| input | `wire logic i_start` | 当前周期触发下一输入组。 |
| input | `wire logic i_sleep` | 偏置组处于暂停状态。 |
| output | `logic [p_width-1:0] o_next` | 下一周期使用的偏置行索引。 |
