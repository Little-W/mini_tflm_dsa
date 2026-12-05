# 数据字范围和命中

### `conv_stream_word_range`

源码：[conv_stream_word_range.sv](../../../rtl/npu/conv/im2col/stream/word_range/conv_stream_word_range.sv)。

![运行字节范围的选择](../figures/conv-stream/word-range-choice.png)

[可编辑图源](../figures/conv-stream/word-range-choice.drawio) · [SVG](../figures/conv-stream/word-range-choice.svg)。各来源的字节范围同时计算，图中的选择为同周期组合逻辑。

参数 `p_word_shift=3`、`p_bytes=8`。输入 `i_source_low[4:0][p_word_shift-1:0]` 为五个来源的字内偏移，`i_chunk_end`、`i_group_end`、`i_coordinate_valid` 为行末、组末及坐标有效；输出 `o_source_available[B-1:0][4:0]` 为各来源逐字节范围，`o_running_available[B-1:0]` 为运行范围。子模块 `conv_word_byte_range` 逐项计算范围，来源 1、2、3 对应行、核位置、连续地址，由 `conv_stream_word_select` 选择。

| 已知输入条件，按优先顺序 | `o_running_available` 来源 |
|---|---|
| `i_chunk_end=1` | `o_source_available[*][1]`，下一行范围。 |
| `i_chunk_end=0` 且 `i_group_end && i_coordinate_valid=1` | `o_source_available[*][2]`，下一核位置范围。 |
| `i_chunk_end=0` 且 `i_group_end && i_coordinate_valid=0` | `o_source_available[*][3]`，连续地址范围。 |

来源 0、4 的逐字节结果也从 `o_source_available` 输出，但不参与这个运行范围选择。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_source_low` | 输入 | `[4:0][p_word_shift-1:0]` | 五个地址来源的字内偏移 |
| `i_chunk_end` | 输入 | 1 位 | 当前输出到达分块行末 |
| `i_group_end` | 输入 | 1 位 | 当前输出到达通道组末尾 |
| `i_coordinate_valid` | 输入 | 1 位 | 下一卷积核坐标有效 |
| `o_source_available` | 输出 | `[p_bytes-1:0][4:0]` | 各来源的逐字节覆盖范围 |
| `o_running_available` | 输出 | `[p_bytes-1:0]` | 选中的运行地址字节范围 |

### `conv_word_byte_range`

参数 `p_offset_width=3`、`p_word_bytes=8`、`p_byte_index=0`。输入 `i_offset[p_offset_width-1:0]` 为字内偏移，输出 `o_available = {1'b0,i_offset} < (p_offset_width+1)'(p_word_bytes-p_byte_index)`。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_offset` | 输入 | `[p_offset_width-1:0]` | 当前地址的字内字节偏移 |
| `o_available` | 输出 | 1 位 | 固定字节编号处于当前字的覆盖范围 |

### `conv_stream_word_select`

参数 `p_bytes=8`。输入 `i_chunk_end`、`i_group_end`、`i_coordinate_valid`，以及 `i_row[B-1:0]`、`i_tap[B-1:0]`、`i_step[B-1:0]`；输出 `o_available[B-1:0] = i_chunk_end ? i_row : (i_group_end && i_coordinate_valid) ? i_tap : i_step`。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_chunk_end` | 输入 | 1 位 | 当前输出到达分块行末 |
| `i_group_end` | 输入 | 1 位 | 当前输出到达通道组末尾 |
| `i_coordinate_valid` | 输入 | 1 位 | 下一卷积核坐标有效 |
| `i_row` | 输入 | `[p_bytes-1:0]` | 下一行地址的字内范围 |
| `i_tap` | 输入 | `[p_bytes-1:0]` | 下一卷积核地址的字内范围 |
| `i_step` | 输入 | `[p_bytes-1:0]` | 连续地址的字内范围 |
| `o_available` | 输出 | `[p_bytes-1:0]` | 选中的字内范围 |

### `conv_stream_word_hits`

源码：[conv_stream_word_hits.sv](../../../rtl/npu/conv/im2col/stream/word_hit/conv_stream_word_hits.sv)。

参数 `p_register_descriptor=1`。共用输入 `i_wait`、`i_valid`、`i_forward`、`i_saved_aligned` 分别指示采用当前缓存响应、数据字有效、采用当前数据字，以及保存字地址满足对齐要求；核位置匹配输入为 `i_tap_live`、`i_tap_saved`、`i_tap_reference`；行匹配输入为 `i_row_live`、`i_row_saved`、`i_row_reference`；描述符数据选择输入为 `i_incoming_select[9:0]`、`i_incoming_candidate[9:0][1:0]`、`i_response_forward`、`i_incoming_saved_valid`、`i_incoming_word_forward`、`i_incoming_reference`。输出 `o_tap_hit`、`o_row_hit`、`o_incoming_hit`。前两项分别由 `conv_word_source_hit` 计算；寄存描述符模式下第三项由 `conv_incoming_word_hit` 计算，否则直接取 `i_incoming_reference`。

| 输出 | 计算来源 |
|---|---|
| `o_tap_hit` | `u_tap` 使用核位置的运行字、保存字及参考匹配位。 |
| `o_row_hit` | `u_row` 使用下一行的运行字、保存字及参考匹配位。 |
| `o_incoming_hit`，`p_register_descriptor=1` | `u_incoming` 对十个描述符来源并行计算命中，并按选择位合并。 |
| `o_incoming_hit`，`p_register_descriptor=0` | 直接取 `i_incoming_reference`。 |

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_wait` | 输入 | 1 位 | 当前操作直接使用缓存响应 |
| `i_valid` | 输入 | 1 位 | 保存字或描述符转发数据有效 |
| `i_forward` | 输入 | 1 位 | 描述符使用运行地址对应的数据字 |
| `i_saved_aligned` | 输入 | 1 位 | 保存字地址位于数据字边界 |
| `i_tap_live` | 输入 | 1 位 | 下一核位置与运行字匹配 |
| `i_tap_saved` | 输入 | 1 位 | 下一核位置与保存字匹配 |
| `i_tap_reference` | 输入 | 1 位 | 下一核位置的四态参考命中结果 |
| `i_row_live` | 输入 | 1 位 | 下一行与运行字匹配 |
| `i_row_saved` | 输入 | 1 位 | 下一行与保存字匹配 |
| `i_row_reference` | 输入 | 1 位 | 下一行的四态参考命中结果 |
| `i_incoming_select` | 输入 | `[9:0]` | 输入描述符的来源选择位 |
| `i_incoming_candidate` | 输入 | `[9:0][1:0]` | 各来源与保存字及运行字的匹配结果 |
| `i_response_forward` | 输入 | 1 位 | 当前操作直接使用缓存响应 |
| `i_incoming_saved_valid` | 输入 | 1 位 | 输入描述符的保存字有效且地址对齐 |
| `i_incoming_word_forward` | 输入 | 1 位 | 保存字使用运行字标签 |
| `i_incoming_reference` | 输入 | 1 位 | 输入描述符的四态参考命中结果 |
| `o_tap_hit` | 输出 | 1 位 | 下一核位置可以复用数据字 |
| `o_row_hit` | 输出 | 1 位 | 下一行可以复用数据字 |
| `o_incoming_hit` | 输出 | 1 位 | 输入描述符可以复用数据字 |

### `conv_word_source_hit`

源码：[conv_word_source_hit.sv](../../../rtl/npu/conv/im2col/stream/word_hit/conv_word_source_hit.sv)。

![核位置或下一行的数据字命中选择](../figures/conv-stream/word-source-hit-choice.png)

[可编辑图源](../figures/conv-stream/word-source-hit-choice.drawio) · [SVG](../figures/conv-stream/word-source-hit-choice.svg)。图中每个分支属于同周期的组合选择。

无参数。输入 `i_live`、`i_saved` 分别表示运行字和保存字是否匹配；`i_wait`、`i_valid`、`i_forward`、`i_saved_aligned` 分别指示采用当前缓存响应、数据字有效、采用运行字，以及保存字地址满足对齐要求，`i_reference` 为四态参考；输出 `o_hit`。输入确定时 `o_hit = i_wait ? i_live : (i_valid && (i_forward ? i_live : (i_saved_aligned && i_saved)))`；输入包含未知位时取 `i_reference`。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_live` | 输入 | 1 位 | 运行字与目标地址匹配 |
| `i_saved` | 输入 | 1 位 | 保存字与目标地址匹配 |
| `i_wait` | 输入 | 1 位 | 当前操作直接使用缓存响应 |
| `i_valid` | 输入 | 1 位 | 保存字或描述符转发数据有效 |
| `i_forward` | 输入 | 1 位 | 描述符使用运行地址对应的数据字 |
| `i_saved_aligned` | 输入 | 1 位 | 保存字地址位于数据字边界 |
| `i_reference` | 输入 | 1 位 | 四态参考命中结果 |
| `o_hit` | 输出 | 1 位 | 所选来源可供给目标读取位置 |

### `conv_incoming_word_hit`

参数 `p_fold_saved_forward=0`。输入 `i_select[9:0]` 为来源选择，`i_candidate[9:0][1:0]` 的低位、高位分别是保存字和运行字匹配；`i_response_forward`、`i_saved_valid`、`i_word_forward` 和 `i_reference` 分别表示响应转发、保存字有效、保存字采用运行字标签和四态参考值。输出 `o_hit`。每个来源先按转发和有效条件选择命中，再由选择位屏蔽并对各位取或；未知输入采用 `i_reference`。

| 已知输入条件 | 第 `k` 个来源的命中位 |
|---|---|
| `i_response_forward=1` | `i_candidate[k][1]`。 |
| `i_response_forward=0`、`i_saved_valid=0` | `0`。 |
| `i_response_forward=0`、`i_saved_valid=1` 且 `p_fold_saved_forward && i_word_forward=1` | `i_candidate[k][1]`。 |
| `i_response_forward=0`、`i_saved_valid=1` 且 `p_fold_saved_forward && i_word_forward=0` | `i_candidate[k][0]`。 |

父模块 `conv_stream_word_hits` 将 `p_fold_saved_forward` 设为 1。`o_hit` 对十个来源的 `i_select[k] && candidate_hit[k]` 取或；参与检查的输入含未知位时输出 `i_reference`。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_select` | 输入 | `[9:0]` | 描述符的来源选择位 |
| `i_candidate` | 输入 | `[9:0][1:0]` | 各来源与保存字及运行字的匹配结果 |
| `i_response_forward` | 输入 | 1 位 | 当前操作直接使用缓存响应 |
| `i_saved_valid` | 输入 | 1 位 | 保存字有效且地址对齐 |
| `i_word_forward` | 输入 | 1 位 | 保存字使用运行字标签 |
| `i_reference` | 输入 | 1 位 | 四态参考命中结果 |
| `o_hit` | 输出 | 1 位 | 描述符首数据字可以复用 |

### `conv_word_step_match`

参数 `p_width=29`、`p_step=0`。输入 `i_a[p_width-1:0]`、`i_target[p_width-1:0]` 为当前字标签与目标；输出 `o_equal` 比较 `(i_a+p_width'(p_step)) mod 2**p_width` 与目标。步长 0、1、2 有专门的比较路径，其他步长及未知输入使用 `add_equal` 参考计算。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_a` | 输入 | `[p_width-1:0]` | 当前数据字标签 |
| `i_target` | 输入 | `[p_width-1:0]` | 目标数据字标签 |
| `o_equal` | 输出 | 1 位 | 固定步长推进后的标签与目标相等 |

### `conv_saved_word_step_match`

参数 `p_width=29`、`p_step=0`。输入 `i_a[p_width-1:0]`、`i_saved[p_width-1:0]`、`i_forward` 分别为当前标签、保存标签和转发选择；输出 `o_equal`。确定输入下，未转发时使用 `conv_word_step_match`，转发时比较截断后的 `p_step` 是否为零；未知输入使用 `add_equal` 参考计算。

| 输入条件 | `o_equal` 的来源 |
|---|---|
| 输入均已知，且 `i_forward=0` | `u_saved` 比较固定步长推进后的 `i_a` 与 `i_saved`。 |
| 输入均已知，且 `i_forward=1` | 检查 `p_width'(p_step)` 是否为零。 |
| 输入含未知位 | `u_reference` 比较固定步长推进后的 `i_a` 与 `reference_target`；`reference_target` 由 `i_forward` 在 `i_a`、`i_saved` 之间选择。 |

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_a` | 输入 | `[p_width-1:0]` | 当前运行地址的数据字标签 |
| `i_saved` | 输入 | `[p_width-1:0]` | 保存的数据字标签 |
| `i_forward` | 输入 | 1 位 | 描述符转发与运行地址相同的数据字 |
| `o_equal` | 输出 | 1 位 | 固定步长推进后可使用所选数据字 |
