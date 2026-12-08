# 分块与地址辅助模块

本节模块除 `conv_descriptor_group_context` 外均为组合逻辑，无时钟或握手接口。

### `conv_cfg_skip_group`

![配置通道组步进](../figures/conv-stream/cfg-skip-dependency.png)

图示已知输入下的分段计算：`low_sum` 由 `i_reduction[16:1]` 与 `i_group_channels` 相加得到；`low_sum[16]=1` 时选择 `high_increment`，否则选择 `high_base`。结果拼接所选高段、`low_sum[15:0]` 和 `i_reduction[0]`。可编辑图源：[`cfg-skip-dependency.drawio`](../figures/conv-stream/cfg-skip-dependency.drawio)。

无参数。`i_reduction[31:0]` 为累加起点，`i_group_channels[15:0]` 为组宽，输出 `o_result[32:0] = {1'b0,i_reduction} + 2*i_group_channels`，保留第 33 位。模块使用 `parallel_prefix_add` 提供四态输入的参考计算。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_reduction` | 输入 | 32 | 配置使用的累加起点。 |
| `i_group_channels` | 输入 | 16 | 单个通道组的宽度。 |
| `o_result` | 输出 | 33 | 累加起点加上两倍通道组宽度的完整结果。 |

### `conv_count_threshold`

参数 `p_width=5`、`p_threshold=0`。输入 `i_count[p_width-1:0]` 为剩余数量，输出 `o_above` 为 `p_width'(p_threshold) < i_count`。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_count` | 输入 | `p_width` | 当前保存或准备的剩余数量。 |
| `o_above` | 输出 | 1 | 剩余数量大于固定阈值时有效。 |

### `conv_descriptor_group_context`

![组范围关系寄存更新](../figures/conv-stream/group-context-update.png)

图中提交可以更新的条件为 `!i_invalid && i_fast && (p_register_descriptor || i_commit_window)`。可编辑图源：[`group-context-update.drawio`](../figures/conv-stream/group-context-update.drawio)。

参数 `p_low_width=5`、`p_register_descriptor=1`；派生参数 `p_high_width=16-p_low_width`。模块保存起始通道高段与组宽高段的小于、相等及加一相等关系。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 通道状态寄存器的时钟。 |
| `rst_n` | 输入 | 1 | 异步低有效复位。 |
| `i_configure` | 输入 | 1 | 指示当前周期接收新配置。 |
| `i_config_group` | 输入 | 16 | 新配置的每组通道数。 |
| `i_group` | 输入 | 16 | 当前配置的每组通道数。 |
| `i_channel` | 输入 | 16 | 当前描述符的起始通道。 |
| `i_commit` | 输入 | 1 | 指示当前周期提交描述符。 |
| `i_invalid` | 输入 | 1 | 指示提交的描述符未通过范围检查。 |
| `i_fast` | 输入 | 1 | 指示提交的描述符复用已准备的通道位置。 |
| `i_commit_channel` | 输入 | 16 | 寄存描述符保存的起始通道。 |
| `i_window_channel` | 输入 | 16 | 已保存窗口的起始通道。 |
| `i_commit_window` | 输入 | 1 | 指示直连描述符采用窗口起始通道。 |
| `i_decode_write` | 输入 | 1 | 指示当前周期完成起始通道解码。 |
| `i_decode_channel` | 输入 | 16 | 解码得到的起始通道。 |
| `o_high_before` | 输出 | 1 | 起始通道高段小于组宽高段。 |
| `o_high_equal` | 输出 | 1 | 起始通道高段等于组宽高段。 |
| `o_high_next_equal` | 输出 | 1 | 起始通道高段加一后等于组宽高段。 |

复位将保存标志置为 `3'b010`。上升沿更新优先级为配置、描述符提交、解码写入。提交无效描述符时保持；快速描述符在寄存模式或 `i_commit_window` 有效时选择提交或窗口通道的比较结果。已知当前通道及组宽时输出保存结果；存在未知位时使用当前输入的组合比较结果。

四组比较同时计算，各组由 `u_high` 比较高段大小与相等关系，并由 `u_high_next` 检查通道高段加一后是否等于组宽高段：

| 结果 | 起始通道 | 组宽 |
|---|---|---|
| `compare_flags[0]` | `i_channel` | `i_group` |
| `compare_flags[1]` | `i_channel` | `i_config_group` |
| `compare_flags[2]` | `i_decode_channel` | `i_group` |
| `compare_flags[3]` | 寄存描述符模式取 `i_commit_channel`，否则取 `i_window_channel` | `i_group` |

### `conv_im2col_group_end_select`

无参数。输入 `i_word_output`、`i_input_s16` 和 `i_end[2:0]`，输出 `o_end`。非缓存字输出选择 `i_end[0]`；缓存字输出按 8 位或 16 位格式分别选择 `i_end[1]` 或 `i_end[2]`。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_word_output` | 输入 | 1 | 指示当前输出使用缓存数据字。 |
| `i_input_s16` | 输入 | 1 | 指示输入样本采用 16 位格式。 |
| `i_end` | 输入 | 3 | 补零、8 位和 16 位格式分别对应的组末标志。 |
| `o_end` | 输出 | 1 | 选中场景对应的组末标志。 |

### `conv_im2col_mask_end`

参数 `p_lanes=8`、`p_contiguous=0`。输入 `i_available[p_lanes-1:0]` 是通道可用掩码，`i_boundary[p_lanes:0]` 是各传输长度的边界标志，输出 `o_end` 是选中长度的边界结果。模块按掩码生成长度选择位并调用 `conv_group_range_select`；`p_contiguous` 为 1 时依据相邻通道变化选择长度，否则依据最高有效通道选择长度。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_available` | 输入 | `p_lanes` | 各输出通道的可用掩码。 |
| `i_boundary` | 输入 | `p_lanes+1` | 各有效传输长度对应的组末标志。 |
| `o_end` | 输出 | 1 | 所选传输长度对应的组末标志。 |

### `conv_im2col_tile_context`

无参数。输入 `i_static_ready`、`i_idle`、`i_stream`、`i_zero_stream`、`i_wait_word`、`i_write_ready`、`i_row_last` 和 `i_chunk_end`。输出 `o_base[2:0]` 分别表示三种接收前置条件：空闲时可以接收；使用保存字或补零输出的最后一行可以被接收；缓存响应的最后一行可以被接收。`o_ready[1:0]` 分别表示常规场景及缓存响应场景是否满足描述符接收条件。空闲条件直接进入 `o_ready[0]`，其余两种条件还要求 `i_chunk_end`。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_static_ready` | 输入 | 1 | 配置和准备阶段允许接收描述符。 |
| `i_idle` | 输入 | 1 | 当前运行状态空闲。 |
| `i_stream` | 输入 | 1 | 当前状态输出已保存的缓存字。 |
| `i_zero_stream` | 输入 | 1 | 当前状态输出填充值。 |
| `i_wait_word` | 输入 | 1 | 当前状态等待缓存响应。 |
| `i_write_ready` | 输入 | 1 | 写入接口能够接收当前输出。 |
| `i_row_last` | 输入 | 1 | 当前输出行为描述符最后一行。 |
| `i_chunk_end` | 输入 | 1 | 当前传输到达输出行末。 |
| `o_base` | 输出 | 3 | 空闲、保存字或补零输出、缓存响应三类场景的接收前置条件。 |
| `o_ready` | 输出 | 2 | 分别指示常规输出和缓存响应场景是否允许接收描述符。 |

### `conv_stream_address_select`

无参数。输入 `i_commit`、`i_invalid`、`i_fast`、`i_transfer`、`i_chunk_end`、`i_row_last`、`i_row_valid`、`i_geometry`、`i_column_advance`、`i_group_end`、`i_coordinate_valid` 和 `i_address_channel`。输出 `o_select[4:0]` 各位依次表示是否允许写入描述符地址、下一行地址、下一核地址、连续字节地址及通道地址：

```text
o_select[0] = i_commit && !i_invalid && i_fast
o_select[1] = i_transfer && i_chunk_end && !i_row_last && i_row_valid && !i_geometry
o_select[2] = i_transfer && i_column_advance && i_group_end && i_coordinate_valid
o_select[3] = i_transfer && i_column_advance && !i_group_end
o_select[4] = i_address_channel
```

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_commit` | 输入 | 1 | 当前周期提交已准备的描述符。 |
| `i_invalid` | 输入 | 1 | 提交的描述符范围无效。 |
| `i_fast` | 输入 | 1 | 提交的描述符具备直通地址上下文。 |
| `i_transfer` | 输入 | 1 | 当前输出传输已被接收。 |
| `i_chunk_end` | 输入 | 1 | 当前传输到达分块行末。 |
| `i_row_last` | 输入 | 1 | 当前行为分块最后一行。 |
| `i_row_valid` | 输入 | 1 | 下一行的地址上下文有效。 |
| `i_geometry` | 输入 | 1 | 当前分块使用几何访问方式。 |
| `i_column_advance` | 输入 | 1 | 当前传输继续推进有效累加列。 |
| `i_group_end` | 输入 | 1 | 当前传输到达通道组末尾。 |
| `i_coordinate_valid` | 输入 | 1 | 下一卷积核位置的地址上下文有效。 |
| `i_address_channel` | 输入 | 1 | 当前状态提交通道计算地址。 |
| `o_select` | 输出 | 5 | 分别允许写入描述符、下一行、下一卷积核位置、连续字节和通道地址。 |

### `conv_tile_group_range_result`

无参数。输入 `i_high_before`、`i_high_equal`、`i_high_next_equal` 为高段比较结果，`i_low_borrow`、`i_low_less` 为低段借位和差值比较，`i_default_allows` 表示组内余量能否容纳默认列数；输出 `o_fits` 通过组合逻辑判断分块是否位于组内：

```text
o_fits = (i_high_before && (!i_low_borrow || !i_high_next_equal ||
          (!i_low_less && i_default_allows))) ||
         (i_high_equal && !i_low_borrow && !i_low_less && i_default_allows)
```

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_high_before` | 输入 | 1 | 起始通道高段小于组宽高段。 |
| `i_high_equal` | 输入 | 1 | 起始通道高段等于组宽高段。 |
| `i_high_next_equal` | 输入 | 1 | 起始通道高段加一后等于组宽高段。 |
| `i_low_borrow` | 输入 | 1 | 低段减法产生借位。 |
| `i_low_less` | 输入 | 1 | 低段差值小于输入列数。 |
| `i_default_allows` | 输入 | 1 | 默认列数允许本次范围选择。 |
| `o_fits` | 输出 | 1 | 输入分块全部处于通道组范围内。 |

### `conv_tile_remaining_range`

![保存余量的范围检查](../figures/conv-stream/remaining-range-dependency.png)

`i_columns=0` 时，`low_covers` 取默认列数与低位余量的比较结果；否则取低位余量是否覆盖 `i_columns` 的结果。`u_low` 输出低位余量小于 `i_columns` 的 `low_less`，后一结果为 `!low_less`。可编辑图源：[`remaining-range-dependency.drawio`](../figures/conv-stream/remaining-range-dependency.drawio)。

参数 `p_width=5`、`p_size=16`。输入 `i_remaining[16:0]` 为带符号余量，`i_columns[p_width-1:0]` 为请求列数，零表示默认 `p_size`；输出 `o_fits` 表示余量非负且足以容纳请求列数。模块调用 `parallel_unsigned_compare` 比较低段，并检查高段是否非零。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_remaining` | 输入 | 17 | 保存窗口起点到通道组末尾的有符号余量。 |
| `i_columns` | 输入 | `p_width` | 输入描述符的请求列数；零表示默认完整分块。 |
| `o_fits` | 输出 | 1 | 余量非负且足以容纳请求列数。 |
