# im2col 几何计算与回绕辅助模块

[返回卷积模块索引](index.md)

本页汇总 `rtl/npu/conv/im2col/geometry`、`geometry/coordinate_range` 与 `shared` 下的坐标步进、地址匹配与行回绕辅助子模块。

## 包含模块

- [`conv_im2col_wrap_state`](#conv_im2col_wrap_state)
- [`conv_im2col_wrap_update_select`](#conv_im2col_wrap_update_select)
- [`conv_group_base_address`](#conv_group_base_address)
- [`conv_history_row_increment`](#conv_history_row_increment)
- [`conv_history_wrap_select`](#conv_history_wrap_select)
- [`conv_output_width_nonzero`](#conv_output_width_nonzero)
- [`conv_word_address_match`](#conv_word_address_match)
- [`conv_coordinate_range`](#conv_coordinate_range)
- [`conv_coordinate_range_result`](#conv_coordinate_range_result)
- [`conv_coordinate_step`](#conv_coordinate_step)
- [`conv_full_address_add`](#conv_full_address_add)

## `conv_im2col_wrap_state`

[卷积模块总览](../conv.md)

![回绕状态逐位更新](../figures/conv/wrap-update-flow.png)

图源：[Draw.io](../figures/conv/wrap-update-flow.drawio) · [SVG](../figures/conv/wrap-update-flow.svg)。

### 功能与时序

从 6 位 `i_row_candidate`、9 位 `i_tap_candidate` 及配置、描述符、流状态生成 3 位 `o_wrap`；内部 `u_wrap_update` 选择写入和值。

时序：`rst_n` 异步复位；配置、提交或流推进等条件决定各位在 `clk` 上升沿更新。图示一个寄存位的写入选择，`wrap_write` 中对应的位为零时该寄存位保持原值。

### 实例层次

![conv_im2col_wrap_state 实例层次](../figures/conv/hierarchy/conv_im2col_wrap_state.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_im2col_wrap_state.drawio)

### 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/conv_im2col_wrap_state.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 回绕状态寄存器的工作时钟。 |
| `rst_n` | 输入 | `1` | 低有效异步复位。 |
| `i_cfg_valid` | 输入 | `1` | 新卷积配置有效。 |
| `i_cfg_ready` | 输入 | `1` | 新卷积配置可被接收。 |
| `i_state` | 输入 | `$bits(conv_im2col_frontend_pkg::st_t)` | 当前运行状态。 |
| `i_tile_commit` | 输入 | `1` | 当前周期接收分块描述符。 |
| `i_descriptor_invalid` | 输入 | `1` | 待接收描述符参数无效。 |
| `i_descriptor_fast` | 输入 | `1` | 待接收描述符具有快速路径数据。 |
| `i_position_update` | 输入 | `1` | 待接收描述符需要更新输出位置。 |
| `i_stream_error` | 输入 | `1` | 当前运行请求返回错误。 |
| `i_stream_accept` | 输入 | `1` | 当前运行输出被接收。 |
| `i_chunk_end` | 输入 | `1` | 当前传输到达输出行末。 |
| `i_row_last` | 输入 | `1` | 当前输出行为分块最后一行。 |
| `i_past_active` | 输入 | `1` | 当前列已经越过有效输出范围。 |
| `i_active_after` | 输入 | `1` | 当前传输之后仍有有效输出列。 |
| `i_group_end` | 输入 | `1` | 当前传输到达通道组末尾。 |
| `i_row_wrap` | 输入 | `1` | 输出位置沿列推进时换行。 |
| `i_tap_wrap` | 输入 | `1` | 卷积核位置沿列推进时换行。 |
| `i_fast_position_valid` | 输入 | `1` | 输出位置快速解码结果有效。 |
| `i_decode_index` | 输入 | `[31:0]` | 通用除法解码的当前计数。 |
| `i_position` | 输入 | `[31:0]` | 分块起始输出位置。 |
| `i_tap` | 输入 | `[31:0]` | 分块初始卷积核位置。 |
| `i_kernel_shape_valid` | 输入 | `1` | 卷积核宽度支持位移解码。 |
| `i_kernel_width` | 输入 | `[15:0]` | 卷积核列数。 |
| `i_row_candidate` | 输入 | `[5:0]` | 配置、描述符和解码得到的输出行回绕候选。 |
| `i_tap_candidate` | 输入 | `[8:0]` | 配置、描述符和解码得到的卷积核回绕候选。 |
| `o_wrap` | 输出 | `[2:0]` | 输出行、当前核位置和初始核位置的回绕标志。 |

## `conv_im2col_wrap_update_select`

[卷积模块总览](../conv.md)

### 功能与时序

在 4 组各 6 位 `i_candidate` 中依次处理配置、提交、描述符检查、错误、流接收及解码候选，输出 3 位 `o_write` 和 `o_value`。

时序：组合，按源码 `case` 顺序选择。

### 逐信号接口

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

## `conv_group_base_address`

[卷积模块总览](../conv.md)

### 功能与时序

将输入基址、像素通道乘积和组内元素偏移按 `i_input_s16` 转换为字节地址并相加，输出 32 位组基址。

时序：组合逻辑。

### 实例层次

![conv_group_base_address 实例层次](../figures/conv/hierarchy/conv_group_base_address.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_group_base_address.drawio)

### 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/conv_group_base_address.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_input_base` | 输入 | `[31:0]` | 输入张量的字节基址 |
| `i_channel_product` | 输入 | `[31:0]` | 当前像素与通道数量的模乘积 |
| `i_group_offset` | 输入 | `[15:0]` | 当前通道组的元素偏移 |
| `i_input_s16` | 输入 | `1` | 每个输入元素占用两个字节 |
| `o_address` | 输出 | `[31:0]` | 按三十二位地址范围回绕的组基址 |

## `conv_history_row_increment`

[卷积模块总览](../conv.md)

### 功能与时序

对 16 位 `i_row` 加一，输出 17 位 `o_row` 及最高进位 `o_carry`。

时序：组合。

### 实例层次

![conv_history_row_increment 实例层次](../figures/conv/hierarchy/conv_history_row_increment.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_history_row_increment.drawio)

### 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/conv_history_row_increment.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_row` | 输入 | `[15:0]` | 已保存的十六位历史行坐标 |
| `o_row` | 输出 | `[16:0]` | 包含最高进位的相邻行坐标 |
| `o_carry` | 输出 | `1` | 十七位计算的最高输出进位 |

## `conv_history_wrap_select`

[卷积模块总览](../conv.md)

### 功能与时序

组合 `i_width_nonzero`、末列与回绕目标比较、位置先后关系，输出 `o_wrap`。

时序：组合。

### 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/conv_history_wrap_select.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_width_nonzero` | 输入 | `1` | 输出图像宽度非零 |
| `i_sum_last_equal` | 输入 | `1` | 步进后的坐标等于历史末列坐标 |
| `i_last_after` | 输入 | `1` | 当前比较结果位于历史末列之后 |
| `i_sum_wrap_equal` | 输入 | `1` | 步进后的坐标等于回绕目标坐标 |
| `i_last_col_high` | 输入 | `1` | 历史末列位于当前低位块的上方 |
| `i_wrap_after` | 输入 | `1` | 当前比较结果位于回绕目标之后 |
| `o_wrap` | 输出 | `1` | 本次位置步进需要回绕 |

## `conv_output_width_nonzero`

[卷积模块总览](../conv.md)

### 功能与时序

检查 16 位 `i_width` 是否非零，输出 `o_nonzero`。

时序：组合。

### 实例层次

![conv_output_width_nonzero 实例层次](../figures/conv/hierarchy/conv_output_width_nonzero.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_output_width_nonzero.drawio)

### 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/conv_output_width_nonzero.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_width` | 输入 | `[15:0]` | 输出图像的完整十六位宽度 |
| `o_nonzero` | 输出 | `1` | 输出宽度至少包含一个有效置位 |

## `conv_word_address_match`

[卷积模块总览](../conv.md)

### 功能与时序

分别计算正常步进和回绕步进后的字地址，依据 `i_wrap` 选择结果并与 `i_target` 比较，输出 `o_equal`。

时序：组合逻辑。

### 实例层次

![conv_word_address_match 实例层次](../figures/conv/hierarchy/conv_word_address_match.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_word_address_match.drawio)

### 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/conv_word_address_match.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_base` | 输入 | `[31:0]` | 当前读取位置的完整字节基址 |
| `i_delta` | 输入 | `[1:0] [31:0]` | 正常推进与回绕推进的两个字节位移 |
| `i_wrap` | 输入 | `1` | 当前推进使用回绕位移 |
| `i_target` | 输入 | `[31:p_word_shift]` | 待匹配数据字的保存标签 |
| `o_equal` | 输出 | `1` | 推进后的字节地址属于目标数据字 |

## `conv_coordinate_range`

[卷积模块总览](../conv.md)

### 功能与时序

输入 `p_width` 位 `i_base`、`i_lower`、`i_upper` 与 `i_block_cross`，输出坐标是否位于下界包含、上界不包含的模区间 `o_valid`。

时序：组合；内部 `u_result` 合并上下界条件。

### 实例层次

![conv_coordinate_range 实例层次](../figures/conv/hierarchy/conv_coordinate_range.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_coordinate_range.drawio)

### 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/coordinate_range/conv_coordinate_range.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_base` | 输入 | `[p_width-1:0]` | 待检查的模坐标。 |
| `i_lower` | 输入 | `[p_width-1:0]` | 有效坐标区间的包含下界。 |
| `i_upper` | 输入 | `[p_width-1:0]` | 有效坐标区间的不包含上界。 |
| `i_block_cross` | 输入 | `1` | 区间两端位于不同的高位分段。 |
| `o_valid` | 输出 | `1` | 待检查坐标位于有效区间。 |

## `conv_coordinate_range_result`

[卷积模块总览](../conv.md)

### 功能与时序

输入上下界高段匹配、低段先后关系和 `i_block_cross`，输出合并范围标志 `o_valid`。

时序：组合。

### 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/coordinate_range/conv_coordinate_range_result.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_lower_equal` | 输入 | `1` | 当前坐标等于区间下界 |
| `i_upper_equal` | 输入 | `1` | 当前坐标等于区间上界 |
| `i_lower_before` | 输入 | `1` | 当前坐标相对区间下界的先后比较结果 |
| `i_upper_before` | 输入 | `1` | 当前坐标相对区间上界的先后比较结果 |
| `i_block_cross` | 输入 | `1` | 坐标区间跨越当前比较块 |
| `o_valid` | 输出 | `1` | 当前比较对象有效 |

## `conv_coordinate_step`

[卷积模块总览](../conv.md)

### 功能与时序

对 `i_base` 加上 `i_delta`，输出定宽 `o_sum`，并检查步进后的坐标是否位于 `[0, i_limit)`。

时序：组合逻辑。

### 逐信号接口

来源：`rtl/npu/conv/im2col/shared/conv_coordinate_step.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_base` | 输入 | `[p_width-1:0]` | 当前坐标的基值。 |
| `i_delta` | 输入 | `[p_width-1:0]` | 待加入坐标的定宽步进量。 |
| `i_limit` | 输入 | `[15:0]` | 有效坐标范围的右端尺寸。 |
| `o_sum` | 输出 | `[p_width-1:0]` | 步进后的完整定宽坐标。 |
| `o_valid` | 输出 | `1` | 步进坐标位于零到尺寸之间的左闭右开区间。 |

## `conv_full_address_add`

[卷积模块总览](../conv.md)

### 功能与时序

将 `i_a` 与 `i_b` 相加，输出 32 位模加法结果 `o_sum`。

时序：组合逻辑。

### 逐信号接口

来源：`rtl/npu/conv/im2col/shared/conv_full_address_add.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_a` | 输入 | `[31:0]` | 起始地址或完整索引 |
| `i_b` | 输入 | `[31:0]` | 本次增加的定宽偏移 |
| `o_sum` | 输出 | `[31:0]` | 三十二位模加法结果 |
