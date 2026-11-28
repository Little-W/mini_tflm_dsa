# 运行状态选择

### `conv_im2col_stream_control`

![流式状态选择结构](../figures/conv-stream/control-structure.png)

图示范围：四个 `source_select` 条件、三个请求子模块及状态选择；输入条件在各模块框中列出，候选状态的计算见正文。

此模块是组合逻辑，根据当前传输到达的位置选择下一状态，并分别计算下一行、下一卷积核位置及组内连续推进的读取请求。状态候选和请求信号的选择顺序如下：

1. `i_chunk_end` 为 1 时选择行推进；最后一行进入 `IDLE`。具备行基址且不使用几何路径时，填充进入 `ZERO_STREAM`，命中缓存字进入 `STREAM`，否则保持 `FETCH` 并选择行读取。其他情况依据行坐标是否有效选择 `ADDRESS` 或 `COORD`。
2. 未到行末且 `i_past_active || !i_active_after` 时选择 `ZERO_STREAM`。
3. 其余情况中，`i_group_end` 为 1 时选择卷积核位置推进：有效坐标地址下，填充进入 `ZERO_STREAM`，命中且当前并非填充时进入 `STREAM`，否则根据 `i_tap_context` 选择请求；坐标地址无效时进入 `ADDRESS`。
4. 其余情况选择组内连续推进：填充进入 `ZERO_STREAM`，未跨越字边界进入 `STREAM`，跨越边界时根据 `i_stream_eligible` 选择请求，默认状态为 `FETCH`。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_chunk_end` | 输入 | 1 | 指示当前输出到达分块末列。 |
| `i_row_last` | 输入 | 1 | 指示当前输出处于分块最后一行。 |
| `i_row_base_valid` | 输入 | 1 | 指示行起点上下文有效。 |
| `i_geometry_tile` | 输入 | 1 | 指示当前分块采用几何计算路径。 |
| `i_next_row_padding` | 输入 | 1 | 指示下一行起点需要填充。 |
| `i_next_row_word_hit` | 输入 | 1 | 指示下一行起点命中可用数据字。 |
| `i_row_coordinate_valid` | 输入 | 1 | 指示下一行坐标上下文有效。 |
| `i_past_active` | 输入 | 1 | 指示当前输出已经越过有效归约范围。 |
| `i_active_after` | 输入 | 1 | 指示推进后仍处于有效归约范围。 |
| `i_group_end` | 输入 | 1 | 指示当前输出到达通道组末尾。 |
| `i_coordinate_address_valid` | 输入 | 1 | 指示当前坐标与地址上下文有效。 |
| `i_next_tap_padding` | 输入 | 1 | 指示下一卷积核位置需要填充。 |
| `i_next_word_equal` | 输入 | 1 | 指示下一位置命中保存的数据字。 |
| `i_padding` | 输入 | 1 | 指示当前输入位置需要填充。 |
| `i_tap_context` | 输入 | 1 | 指示下一卷积核位置具备直接读取上下文。 |
| `i_word_boundary` | 输入 | 1 | 指示当前推进越过数据字边界。 |
| `i_stream_eligible` | 输入 | 1 | 指示流式推进具备读取资格。 |
| `o_state` | 输出 | `conv_im2col_frontend_pkg::st_t` | 给出本次输出后的状态候选。 |
| `o_request_selected` | 输出 | 1 | 指示选择输出推进读取请求。 |
| `o_row_selected` | 输出 | 1 | 指示选择下一行读取请求。 |
| `o_tap_selected` | 输出 | 1 | 指示选择下一卷积核位置读取请求。 |

模块实例化 `conv_stream_row_request`、`conv_stream_tap_request`、`conv_stream_column_request` 和 `onehot_mux`。前三者均为无参数组合模块，各信号均为一位：

#### `conv_stream_row_request`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_selected` | 输入 | 1 | 选择下一行推进。 |
| `i_last` | 输入 | 1 | 当前输出是分块最后一行。 |
| `i_base_valid` | 输入 | 1 | 行起点上下文有效。 |
| `i_geometry` | 输入 | 1 | 当前采用独立几何准备。 |
| `i_padding` | 输入 | 1 | 下一行位置需要填充。 |
| `i_word_hit` | 输入 | 1 | 下一行命中可直接使用的数据字。 |
| `o_request` | 输出 | 1 | 下一行需要请求缓存读取。 |

`o_request = i_selected && !i_last && i_base_valid && !i_geometry && !i_padding && !i_word_hit`。

#### `conv_stream_tap_request`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_selected` | 输入 | 1 | 选择下一卷积核位置。 |
| `i_address_valid` | 输入 | 1 | 当前坐标与地址上下文有效。 |
| `i_next_padding` | 输入 | 1 | 下一卷积核位置需要填充。 |
| `i_word_equal` | 输入 | 1 | 下一位置与保存的数据字相同。 |
| `i_padding` | 输入 | 1 | 当前输入位置需要填充。 |
| `i_context` | 输入 | 1 | 下一位置具有有效读取上下文。 |
| `o_request` | 输出 | 1 | 下一卷积核位置需要请求缓存读取。 |

`o_request = i_selected && i_address_valid && !i_next_padding && (!i_word_equal || i_padding) && i_context`。

#### `conv_stream_column_request`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_selected` | 输入 | 1 | 选择组内连续推进。 |
| `i_padding` | 输入 | 1 | 当前输入位置需要填充。 |
| `i_boundary` | 输入 | 1 | 推进跨越数据字边界。 |
| `i_eligible` | 输入 | 1 | 流式推进具备读取资格。 |
| `o_request` | 输出 | 1 | 组内下一位置需要请求缓存读取。 |

`o_request = i_selected && !i_padding && i_boundary && i_eligible`。

### `conv_im2col_stream_position`

此模块是无参数组合逻辑。`i_chunk_end && !i_row_last` 时，行基址有效且不采用几何路径可同时产生行坐标和行数据推进资格；否则行坐标有效时只产生行坐标推进资格。未到行末、未越过有效范围、推进后仍有效且到达组末时产生核位置坐标推进资格，坐标地址有效时同时产生核位置数据推进资格。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_chunk_end` | 输入 | 1 | 当前传输到达输出行末。 |
| `i_row_last` | 输入 | 1 | 当前输出行为描述符最后一行。 |
| `i_row_base_valid` | 输入 | 1 | 下一行地址具有可用的增量计算起点。 |
| `i_geometry_tile` | 输入 | 1 | 当前分块使用几何预测。 |
| `i_row_coordinate_valid` | 输入 | 1 | 下一行坐标具有可用的增量计算起点。 |
| `i_past_active` | 输入 | 1 | 当前列已越过有效输出范围。 |
| `i_active_after` | 输入 | 1 | 当前传输之后仍有有效输出列。 |
| `i_group_end` | 输入 | 1 | 当前传输到达通道组末尾。 |
| `i_coordinate_address_valid` | 输入 | 1 | 当前坐标及地址可直接推进。 |
| `o_row_coordinate` | 输出 | 1 | 指示可推进下一行坐标。 |
| `o_row_data` | 输出 | 1 | 指示可推进下一行像素和地址。 |
| `o_tap_coordinate` | 输出 | 1 | 指示可推进下一卷积核位置坐标。 |
| `o_tap_data` | 输出 | 1 | 指示可推进下一卷积核位置像素和地址。 |
