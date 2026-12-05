# 传输末列

### `conv_stream_chunk_end`

![传输末列条件](../figures/conv-stream/chunk-end-dependency.png)

图示已知输入下的通道边界、字覆盖及结果计算。非缓存字输出时每个 `selected_word` 位为 1；缓存字输出时按 `i_input_s16` 选择 `i_word_s16` 或 `i_word_s8` 对应位。可编辑图源：[`chunk-end-dependency.drawio`](../figures/conv-stream/chunk-end-dependency.drawio)。

参数 `p_lanes=8`、`p_narrow_lanes=8`。输入 `i_column_lane[p_lanes:0]` 为列范围，`i_group_lane[p_lanes-1:0]`、`i_active_lane[p_lanes-1:0]` 为组范围和累加范围，`i_word_s8[p_lanes-1:0]`、`i_word_s16[p_lanes-1:0]` 为两种格式的字覆盖范围；`i_narrow_output`、`i_past_active`、`i_word_output`、`i_input_s16` 控制窄输出、补零阶段、缓存字输出及输入格式。输出 `o_end`。各通道的列末和范围条件经 `conv_im2col_chunk_lane` 检查，再结合所选格式的字覆盖归并；首通道不在列范围时也输出结束。未知输入使用 `conv_im2col_chunk_end_select` 的参考计算。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_column_lane` | 输入 | `[p_lanes:0]` | 当前及下一通道的分块列范围 |
| `i_group_lane` | 输入 | `[p_lanes-1:0]` | 各通道的通道组范围 |
| `i_active_lane` | 输入 | `[p_lanes-1:0]` | 各通道的有效累加范围 |
| `i_word_s8` | 输入 | `[p_lanes-1:0]` | 8 位格式下缓存字覆盖的通道 |
| `i_word_s16` | 输入 | `[p_lanes-1:0]` | 16 位格式下缓存字覆盖的通道 |
| `i_narrow_output` | 输入 | 1 位 | 输出受窄通道数限制 |
| `i_past_active` | 输入 | 1 位 | 当前输出已越过有效累加范围 |
| `i_word_output` | 输入 | 1 位 | 当前输出使用缓存数据字 |
| `i_input_s16` | 输入 | 1 位 | 输入样本采用 16 位格式 |
| `o_end` | 输出 | 1 位 | 本次输出到达分块行末 |

### `conv_im2col_chunk_lane`

参数 `p_narrow_lane=1`。输入 `i_narrow_output`、`i_column_allowed`、`i_next_column_allowed`、`i_past_active`、`i_group_allowed`、`i_active_allowed`，输出 `o_end = (!i_narrow_output || p_narrow_lane) && i_column_allowed && !i_next_column_allowed && (i_past_active || (i_group_allowed && i_active_allowed))`。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_narrow_output` | 输入 | 1 位 | 输出受窄通道范围限制 |
| `i_column_allowed` | 输入 | 1 位 | 当前通道处于分块列范围内 |
| `i_next_column_allowed` | 输入 | 1 位 | 下一通道处于分块列范围内 |
| `i_past_active` | 输入 | 1 位 | 当前输出已越过有效累加范围 |
| `i_group_allowed` | 输入 | 1 位 | 当前通道处于通道组范围内 |
| `i_active_allowed` | 输入 | 1 位 | 当前通道处于有效累加范围内 |
| `o_end` | 输出 | 1 位 | 当前通道满足末列条件 |

### `conv_im2col_chunk_end_select`

无参数。输入 `i_first_column_allowed`、`i_word_output`、`i_input_s16`、`i_format_end[2:0]`，输出 `o_end`。令 `padding_end = !i_word_output && i_format_end[2]`，则 `o_end = !i_first_column_allowed || (i_input_s16 ? (i_format_end[1] || padding_end) : (i_format_end[0] || padding_end))`。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_first_column_allowed` | 输入 | 1 位 | 首通道处于有效列范围内 |
| `i_word_output` | 输入 | 1 位 | 当前输出使用缓存数据字 |
| `i_input_s16` | 输入 | 1 位 | 输入样本采用 16 位格式 |
| `i_format_end` | 输入 | `[2:0]` | 8 位、16 位及补零输出的末列标志 |
| `o_end` | 输出 | 1 位 | 当前输出到达范围末尾 |
