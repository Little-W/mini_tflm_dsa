# 读取请求

### `conv_im2col_request_control`

![缓存请求有效条件](../figures/conv-stream/request-valid-logic.png)

图示范围：描述符读取、当前数据字读取和输出推进请求的并行组合条件。可编辑图源：[`request-valid-logic.drawio`](../figures/conv-stream/request-valid-logic.drawio)。

本模块为组合逻辑，合并输入描述符读取、当前字读取和已接受输出后的预取请求。参数为 `p_size=16`、`p_rw=$clog2(p_size+1)`、`p_register_descriptor=0`、`p_preview_registered=0`。

描述符分支要求 `i_tile_valid && i_tile_ready && i_incoming_fast && !i_incoming_padding && !i_incoming_word_hit`，并且通过 `conv_im2col_descriptor_request` 的形状和范围检查。当前字分支要求 `i_fetch && !i_current_word_hit`。输出推进分支要求 `i_wr_valid && i_wr_ready`，并且流式、行或卷积核位置请求的条件至少有一项成立。对三个分支执行逻辑或运算，得到 `o_cache_req_valid`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_tile_valid` | 输入 | 1 | 输入分块描述符有效。 |
| `i_tile_ready` | 输入 | 1 | 当前周期允许接收分块。 |
| `i_incoming_fast` | 输入 | 1 | 输入描述符可以复用已准备的上下文。 |
| `i_incoming_padding` | 输入 | 1 | 输入描述符的首个位置需要填充。 |
| `i_incoming_word_hit` | 输入 | 1 | 输入描述符命中可直接使用的数据字。 |
| `i_tile_rows` | 输入 | `p_rw` | 输入分块的有效行数。 |
| `i_tile_cols` | 输入 | `p_rw` | 输入分块的有效列数。 |
| `i_tile_q_before_end` | 输入 | 1 | 输入累加起点小于累加长度。 |
| `i_tile_rows_in_range` | 输入 | 1 | 输入分块的全部行处于空间范围内。 |
| `i_fetch` | 输入 | 1 | 运行状态要求读取当前数据字。 |
| `i_current_word_hit` | 输入 | 1 | 当前运行地址命中保存的数据字。 |
| `i_wr_valid` | 输入 | 1 | 输出数据有效。 |
| `i_wr_ready` | 输入 | 1 | 下游允许接收输出。 |
| `i_stream_request_eligible` | 输入 | 1 | 流式输出推进后满足读取条件。 |
| `i_row_request_eligible` | 输入 | 1 | 进入下一行后满足读取条件。 |
| `i_tap_selected` | 输入 | 1 | 选择下一卷积核位置读取请求。 |
| `o_cache_req_valid` | 输出 | 1 | 当前缓存读取请求有效。 |

### `conv_im2col_descriptor_request`

参数与上节相同。输入 `i_tile_valid`、`i_tile_ready`、`i_incoming_fast`、`i_tile_rows[p_rw-1:0]`、`i_tile_cols[p_rw-1:0]`、`i_tile_q_before_end`、`i_tile_rows_in_range` 的含义与上节对应项一致；输出为 `o_eligible`。当 `i_tile_rows != 0`，行数和列数均不大于 `p_size`，累加起点有效，全部行在范围内，并且 `i_tile_valid && i_tile_ready && i_incoming_fast` 时，形状与接收条件成立；此外必须满足 `!p_register_descriptor || p_preview_registered`。在 `conv_im2col_request_control` 的实例中，三个接收条件输入均接常量 1，实际接收条件在父模块中合并。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_tile_valid` | 输入 | 1 | 输入分块描述符有效。 |
| `i_tile_ready` | 输入 | 1 | 当前周期允许接收分块。 |
| `i_incoming_fast` | 输入 | 1 | 输入描述符可复用已准备的上下文。 |
| `i_tile_rows` | 输入 | `p_rw` | 输入分块的有效行数。 |
| `i_tile_cols` | 输入 | `p_rw` | 输入分块的有效列数。 |
| `i_tile_q_before_end` | 输入 | 1 | 输入累加起点小于累加长度。 |
| `i_tile_rows_in_range` | 输入 | 1 | 输入分块的全部行处于空间范围内。 |
| `o_eligible` | 输出 | 1 | 输入描述符满足快速读取条件。 |
