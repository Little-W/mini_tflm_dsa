# `select_add`

参数默认值：`p_width=32`、`p_split_12bit=0`。

| 端口 | 方向 | 位宽 | 功能 |
|---|---|---|---|
| `i_lhs` | 输入 | signed `p_width` | 左操作数。 |
| `i_rhs0` | 输入 | signed `p_width` | 第一右操作数。 |
| `i_rhs1` | 输入 | signed `p_width` | 第二右操作数。 |
| `i_rhs_select` | 输入 | 1 | 选择第二右操作数。 |
| `i_add_enable` | 输入 | 1 | 加法使能。 |
| `o_sum` | 输出 | signed `p_width` | 定宽结果。 |

`i_rhs_select` 在有符号输入 `i_rhs0` 和 `i_rhs1` 中选择右操作数；`i_add_enable=0` 时输出 `i_lhs`，为 1 时输出宽度为 `p_width` 的模加结果。`p_width=48` 且 `p_split_12bit=1` 时，四个 12 位通道独立相加，通道之间不传递进位。其余配置执行整个向量的定宽加法，内部可分段预计算进位。模块为组合逻辑，无时钟和握手。
