# 请求上下文及组选择

### `conv_stream_request_context`

![读取请求上下文结构](../figures/conv-stream/reqctx-structure.png)

图示范围：连续读取与下一行读取两个并行资格计算。

无参数。输入 `i_zero_stream`、`i_column_after`、`i_active_after`、`i_group_after`、`i_word_boundary` 分别表示补零、推进后列有效、归约有效、组内仍有通道和跨字边界；`i_row_condition[5:0]` 为行请求的六个条件，`i_row_phase[2:0]` 为三个运行阶段，`i_row_word_hit` 为下一行命中。输出 `o_stream_eligible`、`o_row_eligible`、`o_row_context` 分别来自以下两个子模块。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_zero_stream` | 输入 | 1 | 指示当前状态仅输出补零数据。 |
| `i_column_after` | 输入 | 1 | 指示本次输出后仍有分块列。 |
| `i_active_after` | 输入 | 1 | 指示本次输出后仍有有效归约数据。 |
| `i_group_after` | 输入 | 1 | 指示本次输出后仍有同组通道。 |
| `i_word_boundary` | 输入 | 1 | 指示本次输出跨过当前缓存字边界。 |
| `i_row_condition` | 输入 | `[5:0]` | 提供下一行读取的六个条件。 |
| `i_row_phase` | 输入 | `[2:0]` | 提供等待、补零输出和数据输出阶段的有效位。 |
| `i_row_word_hit` | 输入 | 1 | 指示下一行命中可复用的缓存字。 |
| `o_stream_eligible` | 输出 | 1 | 指示输出完成后具备连续读取资格。 |
| `o_row_eligible` | 输出 | 1 | 指示当前输出结束后需要读取下一行。 |
| `o_row_context` | 输出 | 1 | 指示运行阶段允许采用下一行请求上下文。 |

### `conv_stream_request_eligible`

无参数。输入 `i_zero_stream`、`i_column_after`、`i_active_after`、`i_group_after`、`i_word_boundary` 的含义同上，输出 `o_eligible = !i_zero_stream && i_column_after && i_active_after && i_group_after && i_word_boundary`。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_zero_stream` | 输入 | 1 | 指示当前状态仅输出补零数据。 |
| `i_column_after` | 输入 | 1 | 指示本次输出后仍有分块列。 |
| `i_active_after` | 输入 | 1 | 指示本次输出后仍有有效归约数据。 |
| `i_group_after` | 输入 | 1 | 指示本次输出后仍有同组通道。 |
| `i_word_boundary` | 输入 | 1 | 指示本次输出跨过当前缓存字边界。 |
| `o_eligible` | 输出 | 1 | 指示当前输出完成后允许连续读取缓存字。 |

### `conv_stream_row_request_context`

无参数。输入 `i_condition[5:0]` 为地址有效、块结束、存在下一行、行基址有效、普通坐标、非填充条件，`i_phase[2:0]` 为等待、补零和数据输出阶段，`i_word_hit` 为下一行缓存命中。输出 `o_eligible = (&i_condition) && !i_word_hit`，`o_context = (&i_condition) && (|i_phase) && !i_word_hit`。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_condition` | 输入 | `[5:0]` | 提供下一行读取的六个静态条件。 |
| `i_phase` | 输入 | `[2:0]` | 提供等待读取、补零输出和数据输出阶段的有效位。 |
| `i_word_hit` | 输入 | 1 | 指示下一行数据位于可复用的缓存字中。 |
| `o_eligible` | 输出 | 1 | 指示当前输出结束后需要读取下一行数据。 |
| `o_context` | 输出 | 1 | 指示运行阶段允许采用下一行请求的地址和坐标。 |

### `conv_stream_group_selection`

![通道组范围选择结构](../figures/conv-stream/group-selection-structure.png)

图示范围：译码结果分别送入范围选择和范围数值计算的连接。

参数 `p_width=9`。输入 `i_state` 为 `st_t` 状态；`i_q_nonzero`、`i_group_shape`、`i_group_three`、`i_q_before_limit`、`i_decode_match` 为译码条件；`i_configure`、`i_commit`、`i_chunk_end` 为配置、提交和行末条件；`i_candidate[7:0][p_width-1:0]` 为候选。输出 `o_select[7:0]`、`o_value[p_width-1:0]`。模块依次生成译码选择、完整选择和范围结果。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_state` | 输入 | `conv_im2col_frontend_pkg::st_t` | 当前前端运行状态。 |
| `i_q_nonzero` | 输入 | 1 | 指示当前归约起点非零。 |
| `i_group_shape` | 输入 | 1 | 指示通道组支持按二次幂直接解码。 |
| `i_group_three` | 输入 | 1 | 指示当前通道组大小为三。 |
| `i_q_before_limit` | 输入 | 1 | 指示归约起点处于三通道快速解码范围。 |
| `i_decode_match` | 输入 | 1 | 指示通用解码已到达当前归约起点。 |
| `i_configure` | 输入 | 1 | 指示当前周期接收新配置。 |
| `i_commit` | 输入 | 1 | 指示当前周期提交有效的快速描述符。 |
| `i_chunk_end` | 输入 | 1 | 指示当前输出传输到达分块末列。 |
| `i_candidate` | 输入 | `[7:0][p_width-1:0]` | 提供八种通道范围候选。 |
| `o_select` | 输出 | `[7:0]` | 给出完整的候选选择位。 |
| `o_value` | 输出 | `[p_width-1:0]` | 给出当前事件需要保存的通道范围。 |

### `conv_group_decode_select`

无参数。输入 `i_state` 为 `st_t` 状态，`i_q_nonzero`、`i_group_shape`、`i_group_three`、`i_q_before_limit`、`i_decode_match` 为译码条件。输出 `o_select[3:0]`：在 `Q_DECODE` 依次选择零起点、二次幂组、三通道快速路径对应的位 0、1、2；`Q_WAIT` 且解码匹配时选择位 3；其他情况为零。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_state` | 输入 | `conv_im2col_frontend_pkg::st_t` | 当前前端运行状态。 |
| `i_q_nonzero` | 输入 | 1 | 指示当前归约起点非零。 |
| `i_group_shape` | 输入 | 1 | 指示通道组支持按二次幂直接解码。 |
| `i_group_three` | 输入 | 1 | 指示当前通道组大小为三。 |
| `i_q_before_limit` | 输入 | 1 | 指示归约起点处于三通道快速解码范围。 |
| `i_decode_match` | 输入 | 1 | 指示通用解码已到达当前归约起点。 |
| `o_select` | 输出 | `[3:0]` | 给出零起点、二次幂、三通道及通用解码的选择位。 |

### `conv_group_range_choice`

无参数。输入 `i_configure`、`i_commit`、`i_decoded_source[3:0]`、`i_chunk_end`，输出 `o_select[7:0]`。选择优先级为配置位 1、提交位 2、译码位 [6:3]，最后按行末选择位 7 或传输推进位 0。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_configure` | 输入 | 1 | 指示当前周期接收新配置。 |
| `i_commit` | 输入 | 1 | 指示当前周期提交有效的快速描述符。 |
| `i_decoded_source` | 输入 | `[3:0]` | 给出归约解码选择的四种起点范围。 |
| `i_chunk_end` | 输入 | 1 | 指示当前输出传输到达分块末列。 |
| `o_select` | 输出 | `[7:0]` | 给出传输、配置、描述符、四种解码和行首范围的选择位。 |

### `conv_stream_group_value`

参数 `p_width=9`。输入 `i_configure`、`i_commit`、`i_decoded_source[3:0]`、`i_chunk_end`、`i_candidate[7:0][p_width-1:0]`，输出 `o_value[p_width-1:0]`。候选 0、1、2 分别对应推进、配置和提交，3 至 6 为译码，7 为行首；选择优先级与 `conv_group_range_choice` 一致，多位译码通过按位或合并。未知输入使用参考选择计算以保留四态传播。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_configure` | 输入 | 1 | 指示当前周期接收新配置。 |
| `i_commit` | 输入 | 1 | 指示当前周期提交有效的快速描述符。 |
| `i_decoded_source` | 输入 | `[3:0]` | 四种归约解码结果的选择位。 |
| `i_chunk_end` | 输入 | 1 | 指示当前传输到达分块末列。 |
| `i_candidate` | 输入 | `[7:0][p_width-1:0]` | 提供推进、配置、提交、四种解码及行首范围候选。 |
| `o_value` | 输出 | `[p_width-1:0]` | 给出当前事件需要保存的通道范围。 |
