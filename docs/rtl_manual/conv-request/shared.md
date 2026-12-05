# 坐标与地址共享模块

本节各模块均为组合逻辑，没有时钟、复位和内部传输握手。坐标上界采用左闭右开区间。

## `conv_channel_increment_match`

源文件：[`conv_channel_increment_match.sv`](../../../rtl/npu/conv/im2col/shared/conv_channel_increment_match.sv)。按两位一组实例化 `increment_equal_pair`，合并所有分组的相等条件，比较 `i_a` 加一后的 `p_width` 位结果和 `i_target`。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_a` | 输入 | `p_width` 位，加一操作数。 |
| `i_target` | 输入 | `p_width` 位，比较目标。 |
| `o_equal` | 输出 | 1 位，定宽加一结果与目标相等。 |

## `conv_coordinate_limit`

源文件：[`conv_coordinate_limit.sv`](../../../rtl/npu/conv/im2col/shared/conv_coordinate_limit.sv)。高位全零且低 16 位小于上界时输出有效；低位比较由 `parallel_unsigned_compare` 完成。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_coordinate` | 输入 | `p_width` 位坐标。 |
| `i_limit` | 输入 | 16 位排他上界。 |
| `o_valid` | 输出 | 1 位，坐标位于 `[0, i_limit)`。 |

## `conv_coordinate_step`

源文件：[`conv_coordinate_step.sv`](../../../rtl/npu/conv/im2col/shared/conv_coordinate_step.sv)、[`conv_coordinate_step_four_state.sv`](../../../rtl/npu/conv/im2col/shared/conv_coordinate_step_four_state.sv)。二者接口相同。前者实例化后者，并在综合分支中使用并行分段算术和高位分组条件；仿真分支采用后者的结果。后者分别计算定宽坐标和、低位进位、高位零值与低位范围条件，并在仿真遇到未知输入时使用普通加法及无符号比较。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_base` | 输入 | `p_width` 位，坐标基值。 |
| `i_delta` | 输入 | `p_width` 位，坐标位移。 |
| `i_limit` | 输入 | 16 位排他上界。 |
| `o_sum` | 输出 | `i_base + i_delta` 的 `p_width` 位结果。 |
| `o_valid` | 输出 | 1 位，定宽结果位于 `[0, i_limit)`。 |

## `conv_coordinate_step_four_state`

该模块的接口和计算行为如上一节所述，源文件为 [`conv_coordinate_step_four_state.sv`](../../../rtl/npu/conv/im2col/shared/conv_coordinate_step_four_state.sv)。

| 信号 | 方向 | 位宽与作用 |
|---|---|---|
| `i_base` | 输入 | `p_width` 位，坐标基值。 |
| `i_delta` | 输入 | `p_width` 位，坐标位移。 |
| `i_limit` | 输入 | 16 位，排他上界。 |
| `o_sum` | 输出 | `p_width` 位，步进后的定宽坐标。 |
| `o_valid` | 输出 | 1 位，步进坐标位于有效范围。 |

## `conv_coordinate_upper_group`

源文件：[`conv_coordinate_upper_group.sv`](../../../rtl/npu/conv/im2col/shared/conv_coordinate_upper_group.sv)。逐位合并相邻输入的进位关系，对各位是否为零的检查结果执行逻辑与运算，然后输出结果。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_a` | 输入 | `p_bits+1` 位，分组坐标基值，最低位用于相邻进位关系。 |
| `i_b` | 输入 | `p_bits+1` 位，分组位移，最低位用于相邻进位关系。 |
| `o_valid` | 输出 | 1 位，所有分组位满足零值进位关系。 |

## `conv_descriptor_match`

源文件：[`conv_descriptor_match.sv`](../../../rtl/npu/conv/im2col/shared/conv_descriptor_match.sv)。比较两个定宽字段。`p_preserve_groups` 为高时按三位一组比较，并对各组比较结果取与；`p_reduce_group_width` 可指定末级分组。`p_preserve_groups` 为低时直接比较完整字段。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_a` | 输入 | `p_width` 位，第一比较字段。 |
| `i_b` | 输入 | `p_width` 位，第二比较字段。 |
| `o_equal` | 输出 | 1 位，两个完整字段相等。 |

## `conv_full_address_add`

源文件：[`conv_full_address_add.sv`](../../../rtl/npu/conv/im2col/shared/conv_full_address_add.sv)。已知操作数使用 `conv_geometry_movement_add` 的结果，含未知值时使用普通加法结果。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_a` | 输入 | 32 位，起始地址或完整索引。 |
| `i_b` | 输入 | 32 位，定宽偏移。 |
| `o_sum` | 输出 | 32 位模加法结果。 |

| 输入条件 | `o_sum` 的来源 |
|---|---|
| `i_a`、`i_b` 均为已知值 | `u_sum` 以 `i_a` 为 `i_base`、`i_b` 为 `i_delta` 产生 `prepared_sum`。 |
| 输入含未知位 | 使用 `i_a + i_b` 的定宽结果。 |

## `conv_geometry_movement_add`

源文件：[`conv_geometry_movement_add.sv`](../../../rtl/npu/conv/im2col/shared/conv_geometry_movement_add.sv)。实例化 `parallel_prefix_add`，生成 32 位地址和位移的模加结果。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_base` | 输入 | 32 位，起始位置。 |
| `i_delta` | 输入 | 32 位，定宽编码位移。 |
| `o_sum` | 输出 | 32 位和值，舍弃最高进位。 |

## `conv_group_range_select`

源文件：[`conv_group_range_select.sv`](../../../rtl/npu/conv/im2col/shared/conv_group_range_select.sv)。每个输出位对全部选择项执行与或归并，每三项形成一组后再合并各组；多位选择同时有效时结果为各候选逐位或。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_select` | 输入 | `p_choices` 位候选选择条件。 |
| `i_data` | 输入 | `p_choices` 个 `p_width` 位候选。 |
| `o_data` | 输出 | `p_width` 位归并结果。 |
