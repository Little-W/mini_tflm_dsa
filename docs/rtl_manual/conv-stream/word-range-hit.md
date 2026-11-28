# 数据字范围和命中

### `conv_stream_word_range`

![数据字范围结构](../figures/conv-stream/word-range-structure.png)

图示范围：五个来源的逐字节范围计算及运行地址范围选择；同类生成实例合并表示。

参数 `p_word_shift=3`、`p_bytes=8`。输入 `i_source_low[4:0][p_word_shift-1:0]` 为五个来源的字内偏移，`i_chunk_end`、`i_group_end`、`i_coordinate_valid` 为行末、组末及坐标有效；输出 `o_source_available[B-1:0][4:0]` 为各来源逐字节范围，`o_running_available[B-1:0]` 为运行范围。子模块 `conv_word_byte_range` 逐项计算范围，来源 1、2、3 对应行、核位置、连续地址，由 `conv_stream_word_select` 选择。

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

![数据字命中结构](../figures/conv-stream/word-hits-structure.png)

图示范围：核位置、下一行和输入描述符的数据字命中；描述符的两个互斥参数分支分别列出。

参数 `p_register_descriptor=1`。输入共享资格 `i_wait`、`i_valid`、`i_forward`、`i_saved_aligned`；核位置匹配 `i_tap_live`、`i_tap_saved`、`i_tap_reference`；行匹配 `i_row_live`、`i_row_saved`、`i_row_reference`；描述符来源 `i_incoming_select[9:0]`、`i_incoming_candidate[9:0][1:0]`、`i_response_forward`、`i_incoming_saved_valid`、`i_incoming_word_forward`、`i_incoming_reference`。输出 `o_tap_hit`、`o_row_hit`、`o_incoming_hit`。前两项分别由 `conv_word_source_hit` 计算；寄存描述符模式下第三项由 `conv_incoming_word_hit` 计算，否则直接取 `i_incoming_reference`。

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

无参数。输入 `i_live`、`i_saved` 为运行字和保存字的匹配，`i_wait`、`i_valid`、`i_forward`、`i_saved_aligned` 为来源资格，`i_reference` 为四态参考；输出 `o_hit`。输入确定时 `o_hit = i_wait ? i_live : (i_valid && (i_forward ? i_live : (i_saved_aligned && i_saved)))`；输入包含未知位时取 `i_reference`。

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

参数 `p_fold_saved_forward=0`。输入 `i_select[9:0]` 为来源选择，`i_candidate[9:0][1:0]` 的低位、高位分别是保存字和运行字匹配；`i_response_forward`、`i_saved_valid`、`i_word_forward` 和 `i_reference` 分别表示响应转发、保存字有效、保存字采用运行字标签和四态参考值。输出 `o_hit`。每个来源先按转发和有效条件选择命中，再由选择位屏蔽并归约或；未知输入采用 `i_reference`。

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

![固定步长字标签匹配结构](../figures/conv-stream/word-step-match.png)

图示范围：保存字标签比较、参考比较及转发条件下的结果选择。

参数 `p_width=29`、`p_step=0`。输入 `i_a[p_width-1:0]`、`i_saved[p_width-1:0]`、`i_forward` 分别为当前标签、保存标签和转发选择；输出 `o_equal`。确定输入下，未转发时使用 `conv_word_step_match`，转发时比较截断后的 `p_step` 是否为零；未知输入使用 `add_equal` 参考计算。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_a` | 输入 | `[p_width-1:0]` | 当前运行地址的数据字标签 |
| `i_saved` | 输入 | `[p_width-1:0]` | 保存的数据字标签 |
| `i_forward` | 输入 | 1 位 | 描述符转发与运行地址相同的数据字 |
| `o_equal` | 输出 | 1 位 | 固定步长推进后可使用所选数据字 |
