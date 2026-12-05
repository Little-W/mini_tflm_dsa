# 字与组推进

本节均为组合模块。为便于阅读，令 `L=p_lanes`、`S=p_steps`、`T=p_tags`、`W=p_tag_width`、`B=p_bytes`。

### `conv_stream_word_progress`

源码：[conv_stream_word_progress.sv](../../../rtl/npu/conv/im2col/stream/word_progress/conv_stream_word_progress.sv)。

`u_boundary` 与 `u_hit` 分别形成 `o_boundary` 和 `o_hit`，两个分支为并行组合逻辑。这里的 `i_wait` 表示本次直接采用缓存响应。

参数 `p_lanes=8`、`p_tags=3`、`p_tag_width=$clog2(p_tags)`。输入 `i_static_lane[L-1:0]` 标记静态范围内的有效通道，`i_word_s8[L-1:0]`、`i_word_s16[L-1:0]` 为缓存字覆盖范围，`i_boundary_s8[L-1:0]`、`i_boundary_s16[L-1:0]` 为两种格式的步长边界；`i_word_output`、`i_input_s16` 选择输出来源与格式；`i_select[L:0]`、`i_boundary[L:0]`、`i_tag[L:0][W-1:0]` 分别为传输步长选择、边界及标签，`i_equal[T-1:0]` 为标签匹配；`i_wait`、`i_valid`、`i_aligned` 分别指示采用当前缓存响应、数据字有效及地址满足对齐要求，`i_reference` 为四态参考命中。输出 `o_boundary`、`o_hit` 分别由 `conv_stream_word_boundary` 与 `conv_stream_step_hit` 计算。

| 输出 | 同周期组合计算 |
|---|---|
| `o_boundary` | 按 `i_input_s16` 选择格式，并结合对应的字覆盖、步长边界与 `i_static_lane`；对各通道结果取或。 |
| `o_hit` | 每个步长独立计算复用命中；`i_select` 选择并合并步长结果。参与检查的输入含未知位时使用 `i_reference`。 |

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_static_lane` | 输入 | `[p_lanes-1:0]` | 逐位标记各通道是否位于静态有效范围内 |
| `i_word_s8` | 输入 | `[p_lanes-1:0]` | 8 位格式下缓存字覆盖范围 |
| `i_word_s16` | 输入 | `[p_lanes-1:0]` | 16 位格式下缓存字覆盖范围 |
| `i_boundary_s8` | 输入 | `[p_lanes-1:0]` | 8 位格式下各步长的字边界 |
| `i_boundary_s16` | 输入 | `[p_lanes-1:0]` | 16 位格式下各步长的字边界 |
| `i_word_output` | 输入 | 1 位 | 当前输出使用缓存数据字 |
| `i_input_s16` | 输入 | 1 位 | 输入样本采用 16 位格式 |
| `i_select` | 输入 | `[p_lanes:0]` | 传输步长选择位 |
| `i_boundary` | 输入 | `[p_lanes:0]` | 各步长的字边界标志 |
| `i_tag` | 输入 | `[p_lanes:0][p_tag_width-1:0]` | 各步长对应的数据字编号 |
| `i_equal` | 输入 | `[p_tags-1:0]` | 各数据字编号的标签匹配结果 |
| `i_wait` | 输入 | 1 位 | 当前操作直接使用缓存响应 |
| `i_valid` | 输入 | 1 位 | 保存字或描述符转发数据有效 |
| `i_aligned` | 输入 | 1 位 | 保存字地址位于数据字边界 |
| `i_reference` | 输入 | 1 位 | 四态参考命中结果 |
| `o_boundary` | 输出 | 1 位 | 本次传输到达或越过字边界 |
| `o_hit` | 输出 | 1 位 | 传输后可复用当前数据来源 |

### `conv_stream_word_boundary`

参数 `p_lanes=8`。输入 `i_static_lane[L-1:0]`、`i_word_s8[L-1:0]`、`i_word_s16[L-1:0]`、`i_boundary_s8[L-1:0]`、`i_boundary_s16[L-1:0]`、`i_word_output`、`i_input_s16`，含义同上；输出 `o_boundary`。选择格式对应的边界，缓存字输出时还要求数据字覆盖相应通道，最后保留静态范围内有效通道的结果，并对各位执行逻辑或运算。输入未知时按两种格式分别计算并使用条件选择，以保留四态输入的传播行为。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_static_lane` | 输入 | `[p_lanes-1:0]` | 逐位标记各通道是否位于静态有效范围内 |
| `i_word_s8` | 输入 | `[p_lanes-1:0]` | 8 位格式下缓存字覆盖范围 |
| `i_word_s16` | 输入 | `[p_lanes-1:0]` | 16 位格式下缓存字覆盖范围 |
| `i_boundary_s8` | 输入 | `[p_lanes-1:0]` | 8 位格式下各步长的字边界 |
| `i_boundary_s16` | 输入 | `[p_lanes-1:0]` | 16 位格式下各步长的字边界 |
| `i_word_output` | 输入 | 1 位 | 当前输出使用缓存数据字 |
| `i_input_s16` | 输入 | 1 位 | 输入样本采用 16 位格式 |
| `o_boundary` | 输出 | 1 位 | 本次传输到达或越过字边界 |

### `conv_stream_step_hit`

参数 `p_steps=9`、`p_tags=3`、`p_tag_width=$clog2(p_tags)`。输入 `i_select[S-1:0]`、`i_tag[S-1:0][W-1:0]`、`i_boundary[S-1:0]`、`i_equal[T-1:0]`、`i_wait`、`i_valid`、`i_aligned`、`i_reference`，含义与父模块一致；输出 `o_hit`。对每个步长，采用当前缓存响应时使用 `!i_boundary`，否则要求有效、对齐且所选标签匹配；按 `i_select` 屏蔽后对各位取或。参与检查的输入含未知位时输出 `i_reference`。

| 已知输入条件 | 第 `k` 个步长的命中位 |
|---|---|
| `i_wait=1` | `!i_boundary[k]`。 |
| `i_wait=0` | `i_valid && i_aligned && tag_match[k]`。 |

其中 `tag_match[k]` 为各 `j` 项 `(i_tag[k] == W'(j)) && i_equal[j]` 的逻辑或，`j` 取 0 至 `p_tags-1`。最终 `o_hit` 为各 `i_select[k] && step_hit[k]` 的逻辑或，`k` 取 0 至 `p_steps-1`。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_select` | 输入 | `[p_steps-1:0]` | 传输步长选择位 |
| `i_tag` | 输入 | `[p_steps-1:0][p_tag_width-1:0]` | 各步长对应的数据字编号 |
| `i_boundary` | 输入 | `[p_steps-1:0]` | 各步长的字边界标志 |
| `i_equal` | 输入 | `[p_tags-1:0]` | 各数据字编号的标签匹配结果 |
| `i_wait` | 输入 | 1 位 | 当前操作直接使用缓存响应 |
| `i_valid` | 输入 | 1 位 | 保存字或描述符转发数据有效 |
| `i_aligned` | 输入 | 1 位 | 保存字地址位于数据字边界 |
| `i_reference` | 输入 | 1 位 | 四态参考命中结果 |
| `o_hit` | 输出 | 1 位 | 传输后可复用当前数据来源 |

### `conv_stream_group_progress`

源码：[conv_stream_group_progress.sv](../../../rtl/npu/conv/im2col/stream/group_progress/conv_stream_group_progress.sv)。

`u_end` 与 `u_after` 同时计算组末和推进后的组内范围，两个输出均为组合结果。

参数 `p_lanes=8`、`p_narrow_lanes=8`、`p_contiguous=1`。输入 `i_group_range[L:0]` 为组范围，`i_active_lane[L-1:0]`、`i_column_lane[L-1:0]`、`i_static_lane[L-1:0]` 分别标记累加范围、列范围和静态范围内的有效通道，`i_word_s8[L-1:0]`、`i_word_s16[L-1:0]` 为字覆盖；`i_narrow_output`、`i_past_active`、`i_word_output`、`i_input_s16` 为运行控制。输出 `o_end` 表示到达组末，`o_after` 表示推进后仍在组内，分别由 `conv_stream_group_end` 和 `conv_stream_format_range` 计算。

| 输出 | 同周期组合计算 |
|---|---|
| `o_end` | 由 `u_end` 将组边界与输出长度条件合并；连续范围和一般范围的计算方式见下文。 |
| `o_after` | `u_after` 以 `i_group_range[0]` 为首通道许可，以 `i_group_range[L:1]` 为各通道推进后的剩余范围。 |

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_group_range` | 输入 | `[p_lanes:0]` | 当前通道组的逐通道范围 |
| `i_active_lane` | 输入 | `[p_lanes-1:0]` | 各通道的有效累加范围 |
| `i_column_lane` | 输入 | `[p_lanes-1:0]` | 各通道的分块列范围 |
| `i_static_lane` | 输入 | `[p_lanes-1:0]` | 逐位标记各通道是否位于静态有效范围内 |
| `i_word_s8` | 输入 | `[p_lanes-1:0]` | 8 位格式下缓存字覆盖范围 |
| `i_word_s16` | 输入 | `[p_lanes-1:0]` | 16 位格式下缓存字覆盖范围 |
| `i_narrow_output` | 输入 | 1 位 | 输出受窄通道数限制 |
| `i_past_active` | 输入 | 1 位 | 当前输出已越过有效累加范围 |
| `i_word_output` | 输入 | 1 位 | 当前输出使用缓存数据字 |
| `i_input_s16` | 输入 | 1 位 | 输入样本采用 16 位格式 |
| `o_end` | 输出 | 1 位 | 本次输出到达通道组末尾 |
| `o_after` | 输出 | 1 位 | 本次输出推进后仍处于组内 |

### `conv_stream_group_end`

参数 `p_lanes=8`、`p_narrow_lanes=8`、`p_contiguous=1`。输入 `i_group_range[L:0]`、`i_active_lane[L-1:0]`、`i_column_lane[L-1:0]`、`i_word_s8[L-1:0]`、`i_word_s16[L-1:0]`、`i_narrow_output`、`i_past_active`、`i_word_output`、`i_input_s16`，含义同父模块；输出 `o_end`。组边界零位为 `!i_group_range[0]`，其余位为相邻组范围的下降沿；依据窄输出、累加范围、列数和字覆盖确定传输长度，并与边界向量匹配。连续范围配置下确定输入采用并行计算，未知输入使用参考路径。

令 `base[k] = (!i_narrow_output || k < p_narrow_lanes) && i_column_lane[k] && (!i_word_output || (i_input_s16 ? i_word_s16[k] : i_word_s8[k]))`。连续范围且输入均已知时，各组边界的资格如下；`k` 从 1 到 `L`，`base[L]` 按 0 处理。

| 边界 | 该边界的输出长度资格 |
|---|---|
| 0 | `!i_past_active || !base[0]`。 |
| `k`，`i_past_active=0` | `base[k-1] && i_active_lane[k-1]`。 |
| `k`，`i_past_active=1` | `base[k-1] && !base[k]`。 |

`o_end` 对各边界位与相应资格位的结果取或。`p_contiguous=0` 或参与检查的输入含未知位时，使用 RTL 中的 `reference_available`、`reference_selected` 和 `reference_end` 路径。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_group_range` | 输入 | `[p_lanes:0]` | 当前通道组的逐通道范围 |
| `i_active_lane` | 输入 | `[p_lanes-1:0]` | 各通道的有效累加范围 |
| `i_column_lane` | 输入 | `[p_lanes-1:0]` | 各通道的分块列范围 |
| `i_word_s8` | 输入 | `[p_lanes-1:0]` | 8 位格式下缓存字覆盖范围 |
| `i_word_s16` | 输入 | `[p_lanes-1:0]` | 16 位格式下缓存字覆盖范围 |
| `i_narrow_output` | 输入 | 1 位 | 输出受窄通道数限制 |
| `i_past_active` | 输入 | 1 位 | 当前输出已越过有效累加范围 |
| `i_word_output` | 输入 | 1 位 | 当前输出使用缓存数据字 |
| `i_input_s16` | 输入 | 1 位 | 输入样本采用 16 位格式 |
| `o_end` | 输出 | 1 位 | 本次输出到达通道组末尾 |

### `conv_stream_format_range`

参数 `p_lanes=8`。输入 `i_first_allowed`、`i_static_lane[L-1:0]`、`i_word_s8[L-1:0]`、`i_word_s16[L-1:0]`、`i_after_lane[L-1:0]`、`i_word_output`、`i_input_s16`；输出 `o_after`。令 `word = i_input_s16 ? i_word_s16 : i_word_s8`，`effective = {L{!i_word_output}} | word`，则 `o_after = i_first_allowed && (&(~(i_static_lane & effective) | i_after_lane))`。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_first_allowed` | 输入 | 1 位 | 当前首通道处于有效范围内 |
| `i_static_lane` | 输入 | `[p_lanes-1:0]` | 由列数和通道状态确定的范围 |
| `i_word_s8` | 输入 | `[p_lanes-1:0]` | 8 位格式下缓存字覆盖范围 |
| `i_word_s16` | 输入 | `[p_lanes-1:0]` | 16 位格式下缓存字覆盖范围 |
| `i_after_lane` | 输入 | `[p_lanes-1:0]` | 各通道推进一列后的剩余范围 |
| `i_word_output` | 输入 | 1 位 | 当前输出使用缓存数据字 |
| `i_input_s16` | 输入 | 1 位 | 输入样本采用 16 位格式 |
| `o_after` | 输出 | 1 位 | 本次输出推进后仍处于有效范围 |
