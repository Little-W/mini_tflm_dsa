# `bias_mux`

参数默认值：`SIZE=4`、`DATA_WIDTH=32`。

| 端口 | 方向 | 位宽及数组 | 功能 |
|---|---|---|---|
| `bias_sleep` | 输入 | 1 | 选择部分和。 |
| `bias_in` | 输入 | signed `DATA_WIDTH` × `SIZE` | 逐通道偏置。 |
| `ps_in` | 输入 | signed `DATA_WIDTH` × `SIZE` | 已存部分和。 |
| `sum_in` | 输出 | signed `DATA_WIDTH` × `SIZE` | 所选初值。 |

该组合模块对每个通道选择初值：`bias_sleep=0` 时 `sum_in[i]=bias_in[i]`，为 1 时选择 `ps_in[i]`。`SIZE` 为通道数，`DATA_WIDTH` 为每个有符号元素的宽度。模块没有时钟、寄存器或握手。
