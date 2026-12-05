# 样本格式化

### `conv_stream_formatter`

参数为 `p_lanes=2`、`p_word_shift=2`、`p_cache_read_width=32`。模块是组合逻辑，没有时钟或握手接口。`i_word` 右移 `8*i_byte_offset` 位得到 `selected_word`。对于每个通道，当 `i_stream_context && i_mask[lane]` 为 0 时输出零；否则 `i_input_s16` 为 1 时，选择对应的 16 位数据并作为有符号数输出。为 0 时，选择对应的 8 位字节，符号扩展为 9 位后加上 `i_input_offset`，所得 9 位结果再符号扩展为 16 位。加法保留低 9 位。

| 通道条件 | `o_data[lane]` 的来源 |
|---|---|
| `i_stream_context` 或 `i_mask[lane]` 为 0 | 16 位零。 |
| 两者均为 1，且 `i_input_s16=1` | 从 `selected_word` 按 `lane*16` 选出的 16 位样本。 |
| 两者均为 1，且 `i_input_s16=0` | 对应字节经 9 位符号扩展、偏移相加和 16 位符号扩展后的结果。 |

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_word` | 输入 | `p_cache_read_width` | 提供缓存数据字。 |
| `i_byte_offset` | 输入 | `p_word_shift` | 指定数据字内的字节偏移。 |
| `i_stream_context` | 输入 | 1 | 指示当前处于使用流式数据的上下文。 |
| `i_input_s16` | 输入 | 1 | 选择 16 位输入格式。 |
| `i_input_offset` | 输入 | 9 | 提供 8 位输入样本的加法偏移。 |
| `i_mask` | 输入 | `p_lanes` | 指定各通道的输出掩码。 |
| `o_data` | 输出 | 每个元素为 16 位有符号数，共 `p_lanes` 个元素 | 给出各通道格式化后的结果。 |

### `conv_im2col_sample_offsets`

参数 `p_lanes=8`。组合逻辑对每一通道计算 `o_sum[lane] = {i_data[lane][7], i_data[lane]} + i_offset`，结果为 9 位模加。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_data` | 输入 | `[p_lanes-1:0][7:0]` | 提供各通道的 8 位有符号样本。 |
| `i_offset` | 输入 | 9 | 提供各通道共用的加法偏移。 |
| `o_sum` | 输出 | `[p_lanes-1:0][8:0]` | 给出各通道的 9 位模加结果。 |
