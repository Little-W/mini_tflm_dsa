# 通道组范围

本节均为组合模块。信号未注明宽度时为一位；参数常量转换遵循 RTL 指定的位宽。

### `conv_im2col_group_ranges`

![通道组的直接范围计算](../figures/conv-stream/group-range-direct.png)

图示配置范围及来源 0 至 4 的高低段并行比较。配置范围使用 `u_configured_remaining` 和 `u_configured_high`，直接范围使用各来源的 `u_remaining` 和 `u_high`；逐通道的 `u_range` 使用差值低位及高段非零条件产生相应范围位。可编辑图源：[`group-range-direct.drawio`](../figures/conv-stream/group-range-direct.drawio)。

参数 `p_lanes=8`、`p_narrow_lanes=8`、`p_saved_group_lanes=8`、`p_contiguous_chunk=1`。输入 `i_cfg_group_c[15:0]`、`i_group_c[15:0]`、`i_channel[15:0]`、`i_channel_source[5:0][15:0]` 分别为新组宽、当前组宽、当前通道和六个候选起点；`i_range[p_saved_group_lanes:0]` 为保存的范围；`i_active_lane[p_lanes:0]`、`i_column_lane[p_lanes:0]`、`i_word_lane[p_lanes-1:0]` 为有效累加列、分块列和缓存字的范围；`i_chunk_selected[p_lanes:0]` 选择传输长度，`i_chunk_lane[p_lanes-1:0]` 逐位标记本次传输包含的通道；`i_narrow_output`、`i_word_output_q` 分别表示窄输出和缓存字输出。

输出 `o_cfg_range[p_saved_group_lanes:0]` 为配置范围，`o_next_range[5:0][p_saved_group_lanes:0]` 为六个来源范围，`o_transfer_range[p_saved_group_lanes:0]` 为实际传输后的范围，`o_lane_allowed[p_lanes-1:0]` 直接取 `i_range` 低位，`o_after_chunk = i_range[0] && (&(~i_chunk_lane | i_range[p_lanes:1]))`。来源 0 至 4 按对应 `i_channel_source` 计算；来源 5 使用当前通道和 `i_chunk_selected` 确定的步长。实际传输到达组末时，传输后范围选择来源 0。`p_contiguous_chunk` 决定长度选择使用相邻通道边界还是最高有效通道。此模块引用 `i_range[p_lanes:0]`，参数应满足 `p_saved_group_lanes >= p_lanes`。

来源 5 对每种步长和通道并行计算 `range_allowed`，再与 `i_chunk_selected` 对应位相与并对步长取或，得到 `o_next_range[5]`。传输后的候选范围在当前步长到达组末时取 `o_next_range[0]`，其他情况下取 `range_allowed`；`u_transfer_range` 根据 `transfer_selected` 选择实际传输后的范围。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_cfg_group_c` | 输入 | `[15:0]` | 待接收配置的每组通道数。 |
| `i_group_c` | 输入 | `[15:0]` | 当前配置的每组通道数。 |
| `i_channel` | 输入 | `[15:0]` | 当前输出的组内通道坐标。 |
| `i_channel_source` | 输入 | `[5:0][15:0]` | 六种范围来源的通道坐标。 |
| `i_range` | 输入 | `[p_saved_group_lanes:0]` | 保存的当前组剩余范围。 |
| `i_active_lane` | 输入 | `[p_lanes:0]` | 有效累加列的逐通道范围。 |
| `i_column_lane` | 输入 | `[p_lanes:0]` | 当前分块列的逐通道范围。 |
| `i_word_lane` | 输入 | `[p_lanes-1:0]` | 当前缓存字能够提供的通道。 |
| `i_chunk_selected` | 输入 | `[p_lanes:0]` | 当前传输长度的独热选择。 |
| `i_chunk_lane` | 输入 | `[p_lanes-1:0]` | 逐位标记当前传输包含的通道。 |
| `i_narrow_output` | 输入 | 1 | 指示输出受总线窄通道数限制。 |
| `i_word_output_q` | 输入 | 1 | 指示当前输出使用缓存数据字。 |
| `o_cfg_range` | 输出 | `[p_saved_group_lanes:0]` | 给出配置接收时保存的通道范围。 |
| `o_next_range` | 输出 | `[5:0][p_saved_group_lanes:0]` | 给出六种起点对应的通道范围。 |
| `o_transfer_range` | 输出 | `[p_saved_group_lanes:0]` | 给出当前传输完成后的通道范围。 |
| `o_lane_allowed` | 输出 | `[p_lanes-1:0]` | 给出当前组允许输出的通道。 |
| `o_after_chunk` | 输出 | 1 | 指示当前传输后组内仍有剩余通道。 |

### `conv_group_high_compare`

参数 `p_width=11`。输入 `i_group[p_width-1:0]`、`i_channel[p_width-1:0]` 分别为组宽和通道高段；输出 `o_equal`、`o_next_equal`、`o_last` 分别为相等、通道高段定宽加一后相等、通道高段全一。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_group` | 输入 | `[p_width-1:0]` | 配置通道组大小的高段。 |
| `i_channel` | 输入 | `[p_width-1:0]` | 当前通道坐标的高段。 |
| `o_equal` | 输出 | 1 | 指示两个高段相等。 |
| `o_next_equal` | 输出 | 1 | 指示通道高段定宽加一后与组宽高段相等。 |
| `o_last` | 输出 | 1 | 指示通道高段全部为一。 |

### `conv_group_lane_range`

参数 `p_width=4`、`p_lane=0`。输入 `i_high_nonzero` 为余量高段非零，`i_remaining[p_width-1:0]` 为低段；输出 `o_allowed = i_high_nonzero || p_width'(p_lane) < i_remaining`。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_high_nonzero` | 输入 | 1 | 指示完整剩余数量的高段非零。 |
| `i_remaining` | 输入 | `[p_width-1:0]` | 完整剩余数量的低段。 |
| `o_allowed` | 输出 | 1 | 指示指定通道位于剩余范围内。 |

### `conv_channel_range_compare`

参数 `p_width=5`、`p_step=1`、`p_lane=0`。输入 `i_remaining_low[p_width-1:0]`、`i_channel_low[p_width-1:0]`、`i_remaining_borrow`、`i_high_nonzero`、`i_channel_high_last` 分别为余量低段、通道低段、借位、高段非零和通道高段全一；输出 `o_allowed`。令 `outside` 为 `conv_channel_outside_interval` 的结果，`wrap` 为 `conv_channel_wrap_threshold` 的结果，则 `o_allowed = i_high_nonzero || ((i_remaining_borrow && i_channel_high_last) != (wrap && i_channel_high_last)) || outside`。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_remaining_low` | 输入 | `[p_width-1:0]` | 剩余有效通道数量的低段。 |
| `i_channel_low` | 输入 | `[p_width-1:0]` | 当前通道坐标的低段。 |
| `i_remaining_borrow` | 输入 | 1 | 剩余通道差值的借位标志。 |
| `i_high_nonzero` | 输入 | 1 | 剩余有效通道数量的高段非零标志。 |
| `i_channel_high_last` | 输入 | 1 | 指示当前通道高段全部为一。 |
| `o_allowed` | 输出 | 1 | 指示当前通道位于允许访问的范围内。 |

### `conv_channel_outside_interval`

参数 `p_width=5`、`p_step=1`、`p_lane=0`。输入 `i_remaining_low[p_width-1:0]`，输出 `o_outside = (p_step != 0 && i_remaining_low < p_width'(p_step)) || (i_remaining_low > p_width'(p_step+p_lane))`。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_remaining_low` | 输入 | `[p_width-1:0]` | 剩余有效通道数量的低段。 |
| `o_outside` | 输出 | 1 | 指示低段余量位于指定步长和通道所确定的区间外。 |

### `conv_channel_wrap_threshold`

参数 `p_width=5`、`p_step=1`。输入 `i_channel_low[p_width-1:0]`，输出 `o_wrap`；步长为零时输出零，否则输出 `i_channel_low > p_width'((1<<p_width)-p_step-1)`。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_channel_low` | 输入 | `[p_width-1:0]` | 当前通道坐标的低段。 |
| `o_wrap` | 输出 | 1 | 指示通道低段在指定步长下回绕。 |
