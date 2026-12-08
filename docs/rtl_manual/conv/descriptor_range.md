# im2col 描述符窗口范围与边界判定

[返回卷积模块索引](index.md)

本页汇总 `rtl/npu/conv/im2col/descriptor/range` 与 `range/bounds` 下的窗口坐标定位、边界校验与有效范围判定子模块。

## 包含模块

- [`conv_descriptor_position`](#conv_descriptor_position)
- [`conv_descriptor_qualify`](#conv_descriptor_qualify)
- [`conv_descriptor_window_target`](#conv_descriptor_window_target)
- [`conv_descriptor_bounds`](#conv_descriptor_bounds)
- [`conv_descriptor_extent`](#conv_descriptor_extent)
- [`conv_descriptor_group_fits`](#conv_descriptor_group_fits)
- [`conv_descriptor_row_range_result`](#conv_descriptor_row_range_result)

## `conv_descriptor_position`

[卷积模块总览](../conv.md)

### 功能与时序

输入 32 位提交位置与目标位置、`p_count_width` 位行数及配置、提交、无效条件；输出 `o_equal`。

时序：复位清零保存终点；有效提交在上升沿保存提交位置加行数，配置接收优先且保持终点；目标比较为组合。

### 实例层次

![conv_descriptor_position 实例层次](../figures/conv/hierarchy/conv_descriptor_position.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_position.drawio)

### 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/range/conv_descriptor_position.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 描述符时钟 |
| `rst_n` | 输入 | `1` | 异步低有效复位 |
| `i_configure` | 输入 | `1` | 当前周期接收新配置 |
| `i_commit` | 输入 | `1` | 当前周期提交描述符 |
| `i_invalid` | 输入 | `1` | 提交描述符未通过范围检查 |
| `i_commit_position` | 输入 | `[31:0]` | 提交描述符的空间起点 |
| `i_commit_rows` | 输入 | `[p_count_width-1:0]` | 提交描述符的有效行数 |
| `i_position` | 输入 | `[31:0]` | 当前描述符的空间起点 |
| `i_rows` | 输入 | `[p_count_width-1:0]` | 当前描述符的有效行数 |
| `i_target` | 输入 | `[31:0]` | 待接收描述符的空间起点 |
| `o_equal` | 输出 | `1` | 待接收起点紧随当前分块 |

## `conv_descriptor_qualify`

[卷积模块总览](../conv.md)

### 功能与时序

将 `p_flags` 位 `i_flags` 与 `p_expected` 比较，结合 2 位 `i_window` 和 `p_window_priority` 产生 `o_valid`。

时序：组合。

### 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/range/conv_descriptor_qualify.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_flags` | 输入 | `[p_flags-1:0]` | 当前候选各项检查条件的结果 |
| `i_window` | 输入 | `[1:0]` | 优先窗口的上下文及匹配条件 |
| `o_valid` | 输出 | `1` | 当前候选通过全部条件检查 |

## `conv_descriptor_window_target`

[卷积模块总览](../conv.md)

### 功能与时序

输入 32 位待准备和已保存的累加起点、33 位 `i_step`、32 位 `i_target`，输出完整目标比较结果 `o_equal`。

时序：`i_write` 有效时在 `i_clk` 上升沿保存 33 位准备目标，其后组合比较。

### 实例层次

![conv_descriptor_window_target 实例层次](../figures/conv/hierarchy/conv_descriptor_window_target.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_window_target.drawio)

### 逐信号接口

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

## `conv_descriptor_bounds`

[卷积模块总览](../conv.md) · [描述符模块](conv_im2col_descriptor.md)

### 功能与时序

模块检查描述符的空间行范围、累加起点以及通道组内的列范围。`u_extent` 产生空间行和累加范围标志。`p_tile_count_w < 16` 时，`g_incoming_group_range.u_fits` 计算通道组余量，并由参数决定是否使用保存的高段关系；否则直接比较列数与 32 位通道组余量。所有输出均为组合逻辑，无时钟、复位或握手端口。

![描述符范围检查](../figures/conv/descriptor-bounds.png)

图中下方路径对应 `p_tile_count_w < 16`。图源：[descriptor-bounds.drawio](../figures/conv/descriptor-bounds.drawio)。

### 实例层次

![conv_descriptor_bounds 实例层次](../figures/conv/hierarchy/conv_descriptor_bounds.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_bounds.drawio)

### 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/range/bounds/conv_descriptor_bounds.sv`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_tile_p0` | 输入 | `[31:0]` | 描述符的空间起点。 |
| `i_tile_q0` | 输入 | `[31:0]` | 描述符的累加起点。 |
| `i_tile_rows` | 输入 | `[p_rw-1:0]` | 描述符包含的有效行数。 |
| `i_reduction_len` | 输入 | `[31:0]` | 配置的累加长度。 |
| `i_position_count` | 输入 | `[31:0]` | 配置的空间位置数量。 |
| `i_position_high_minus_one_q` | 输入 | `[p_row_high_w-1:0]` | 空间位置数量高段减一的保存值。 |
| `i_channel` | 输入 | `[15:0]` | 当前分块的组内起始通道。 |
| `i_channel_extended` | 输入 | `[31:0]` | 组内起始通道的扩展值，用于宽列计数分支。 |
| `i_group` | 输入 | `[15:0]` | 当前通道组包含的通道数。 |
| `i_columns` | 输入 | `[p_tile_count_w-1:0]` | 分块列数。 |
| `i_high_relation` | 输入 | `[2:0]` | 已保存的通道与组上限高段关系。 |
| `o_tile_rows_in_range` | 输出 | `1` | 描述符的全部空间行处于有效范围。 |
| `o_tile_q_before_end` | 输出 | `1` | 描述符累加起点小于累加长度。 |
| `o_group_fits` | 输出 | `1` | 分块列范围满足当前通道组余量条件。 |

## `conv_descriptor_extent`

[卷积模块总览](../conv.md)

### 功能与时序

根据 `i_tile_p0`、`i_tile_rows`、`i_position_count` 检查空间范围，根据 `i_tile_q0` 和 `i_reduction_len` 产生 `o_tile_q_before_end`。

时序：组合逻辑。

### 实例层次

![conv_descriptor_extent 实例层次](../figures/conv/hierarchy/conv_descriptor_extent.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_extent.drawio)

### 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/range/bounds/conv_descriptor_extent.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_tile_p0` | 输入 | `[31:0]` | 描述符空间起点 |
| `i_tile_q0` | 输入 | `[31:0]` | 描述符累加起点 |
| `i_tile_rows` | 输入 | `[p_rw-1:0]` | 描述符有效行数 |
| `i_reduction_len` | 输入 | `[31:0]` | 当前配置的累加长度 |
| `i_position_count` | 输入 | `[31:0]` | 当前配置的空间位置数量 |
| `i_position_high_minus_one_q` | 输入 | `[p_row_high_w-1:0]` | 位置数量高段减一的保存值 |
| `o_tile_rows_in_range` | 输出 | `1` | 描述符全部行处于有效范围 |
| `o_tile_q_before_end` | 输出 | `1` | 累加起点小于有效累加长度 |

## `conv_descriptor_group_fits`

[卷积模块总览](../conv.md)

### 功能与时序

输入 16 位 `i_channel`、`i_group`、`p_low_width` 位 `i_columns` 和 3 位 `i_high_relation`，输出列范围是否适合通道组的 `o_fits`。

时序：组合；`p_saved_high` 控制是否使用保存的高位关系。

### 实例层次

![conv_descriptor_group_fits 实例层次](../figures/conv/hierarchy/conv_descriptor_group_fits.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_group_fits.drawio)

### 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/range/bounds/conv_descriptor_group_fits.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_channel` | 输入 | `[15:0]` | 当前分块的组内起始通道 |
| `i_group` | 输入 | `[15:0]` | 当前配置的组内通道数 |
| `i_columns` | 输入 | `[p_low_width-1:0]` | 当前分块实际保存的列数 |
| `i_high_relation` | 输入 | `[2:0]` | 已保存的高段加一相等、相等、小于标志 |
| `o_fits` | 输出 | `1` | 当前列范围满足完整模减法的余量条件 |

## `conv_descriptor_row_range_result`

[卷积模块总览](../conv.md)

### 功能与时序

合并 `i_high_before`、`i_high_equal`、`i_high_last`、`i_low_carry`、`i_low_within`，输出描述符全部行是否在范围内的 `o_within`。

时序：组合。

### 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/range/bounds/conv_descriptor_row_range_result.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_high_before` | 输入 | `1` | 位置高段小于上限高段 |
| `i_high_equal` | 输入 | `1` | 位置高段等于上限高段 |
| `i_high_last` | 输入 | `1` | 位置高段加一后等于上限高段 |
| `i_low_carry` | 输入 | `1` | 位置低段和行数相加的进位 |
| `i_low_within` | 输入 | `1` | 位置低段终点未超过上限低段 |
| `o_within` | 输出 | `1` | 描述符全部行处于位置范围内 |
