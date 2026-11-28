# 格式化选择与加法

### `conv_im2col_formatter_mux`

参数 `p_choices=8`、`p_width=16`。输入 `i_select[p_choices-1:0]`、`i_data[p_choices-1:0][p_width-1:0]`，输出 `o_data[p_width-1:0]`。每三个候选递归分组，叶节点计算各选择位屏蔽的数据按位或；`conv_im2col_formatter_reduce` 合并组输出。多个选择位有效时结果为所选数据的按位或。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_select` | 输入 | `[p_choices-1:0]` | 候选数据选择位 |
| `i_data` | 输入 | `[p_choices-1:0][p_width-1:0]` | 并行候选数据 |
| `o_data` | 输出 | `[p_width-1:0]` | 选中数据的按位或结果 |

### `conv_im2col_formatter_reduce`

参数 `p_count=6`、`p_width=1`。输入 `i_data[p_count-1:0][p_width-1:0]`，输出 `o_data[p_width-1:0]`。最多六项时直接逐位或，更多项每六项递归归并。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_data` | 输入 | `[p_count-1:0][p_width-1:0]` | 待归并的数据 |
| `o_data` | 输出 | `[p_width-1:0]` | 输入数据的按位或结果 |

### `conv_im2col_sample_sum`

无参数。输入 `i_a[8:0]`、`i_b[8:0]`，输出 `o_sum[8:0] = (i_a+i_b) mod 512`。三个 `conv_im2col_sample_sum_group` 并行计算三位段的两个进位候选和生成、传播标志，选择后组成结果。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_a` | 输入 | `[8:0]` | 第一个加数 |
| `i_b` | 输入 | `[8:0]` | 第二个加数 |
| `o_sum` | 输出 | `[8:0]` | 9 位模加结果 |

### `conv_im2col_sample_sum_group`

无参数。输入 `i_a[2:0]`、`i_b[2:0]`；输出 `o_zero[2:0]`、`o_one[2:0]`、`o_generate`、`o_propagate`。前两项为输入进位分别为零和一时的三位和值，第三项为零进位时的输出进位，`o_propagate = &(i_a | i_b)`。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_a` | 输入 | `[2:0]` | 第一个加数 |
| `i_b` | 输入 | `[2:0]` | 第二个加数 |
| `o_zero` | 输出 | `[2:0]` | 输入进位为零时的和值 |
| `o_one` | 输出 | `[2:0]` | 输入进位为一时的和值 |
| `o_generate` | 输出 | 1 位 | 零输入进位时产生的输出进位 |
| `o_propagate` | 输出 | 1 位 | 输入进位传播标志 |
