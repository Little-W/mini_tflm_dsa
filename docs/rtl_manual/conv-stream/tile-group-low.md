# 分块低位范围

### `conv_tile_group_low`

![低位范围的通用计算](../figures/conv-stream/tile-low-general.png)

图示通用参数分支在输入已知时的并行计算，默认列数按 `p_width` 截断；`p_width=5 && p_size=16` 时使用 `conv_tile_group_low5` 专用实现。可编辑图源：[`tile-low-general.drawio`](../figures/conv-stream/tile-low-general.drawio)。

参数 `p_width=5`、`p_size=16`。输入 `i_group[p_width-1:0]`、`i_first[p_width-1:0]`、`i_columns[p_width-1:0]` 分别为组宽、起点及列数低段。令 `d=(i_group-i_first) mod 2**p_width`，输出 `o_borrow = i_group < i_first`、`o_less = d < i_columns`、`o_default_allows = (|i_columns) || p_width'(p_size) <= d`。参数为五位及十六列时实例化 `conv_tile_group_low5`，其他情况使用通用比较。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_group` | 输入 | `[p_width-1:0]` | 通道组宽度的低段。 |
| `i_first` | 输入 | `[p_width-1:0]` | 起始通道的低段。 |
| `i_columns` | 输入 | `[p_width-1:0]` | 输入描述符的列数。 |
| `o_borrow` | 输出 | 1 | 指示通道余量低段产生借位。 |
| `o_less` | 输出 | 1 | 指示通道余量低段小于输入列数。 |
| `o_default_allows` | 输出 | 1 | 指示显式列数非零或低段余量允许默认分块长度。 |

### `conv_tile_group_low5`

无参数。输入 `i_group[4:0]`、`i_first[4:0]`、`i_columns[4:0]`；输出 `o_borrow`、`o_less`、`o_default_allows`，含义与上节相同。低三位减法和高两位在两种借位下并行计算，再选择最终结果。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_group` | 输入 | `[4:0]` | 通道组宽度的低五位。 |
| `i_first` | 输入 | `[4:0]` | 起始通道的低五位。 |
| `i_columns` | 输入 | `[4:0]` | 输入分块的五位列数。 |
| `o_borrow` | 输出 | 1 | 指示减法产生借位。 |
| `o_less` | 输出 | 1 | 指示差值小于输入列数。 |
| `o_default_allows` | 输出 | 1 | 指示显式列数非零或差值允许默认列数。 |

### `conv_tile_low_difference`

无参数。输入 `i_a[2:0]`、`i_b[2:0]`，输出 `o_difference[2:0]` 为模 8 差值、`o_borrow` 为借位。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_a` | 输入 | `[2:0]` | 被减数。 |
| `i_b` | 输入 | `[2:0]` | 减数。 |
| `o_difference` | 输出 | `[2:0]` | 给出模 8 差值。 |
| `o_borrow` | 输出 | 1 | 指示减法产生借位。 |

### `conv_tile_high_compare`

参数 `p_borrow=0`。输入 `i_a[1:0]`、`i_b[1:0]`、`i_target[1:0]`；令 `d=(i_a-i_b-p_borrow) mod 4`，输出 `o_less`、`o_equal`、`o_borrow`、`o_top` 分别为差值小于目标、相等、减法借位、差值最高位。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_a` | 输入 | `[1:0]` | 被减数。 |
| `i_b` | 输入 | `[1:0]` | 减数。 |
| `i_target` | 输入 | `[1:0]` | 差值的比较目标。 |
| `o_less` | 输出 | 1 | 指示差值小于比较目标。 |
| `o_equal` | 输出 | 1 | 指示差值等于比较目标。 |
| `o_borrow` | 输出 | 1 | 指示减法产生借位。 |
| `o_top` | 输出 | 1 | 给出差值的最高位。 |

### `conv_tile_low_less_select`

无参数。输入 `i_high_less[1:0]`、`i_high_equal[1:0]` 为两种借位下的高段比较，`i_low_borrow` 选择高段结果，`i_low_less` 为低段比较；输出 `o_less = i_high_less[i_low_borrow] || (i_high_equal[i_low_borrow] && i_low_less)`。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_high_less` | 输入 | `[1:0]` | 两种低段借位条件下的高段小于标志。 |
| `i_high_equal` | 输入 | `[1:0]` | 两种低段借位条件下的高段相等标志。 |
| `i_low_borrow` | 输入 | 1 | 低段减法的借位，也是高段结果选择位。 |
| `i_low_less` | 输入 | 1 | 指示低段差值小于输入列数。 |
| `o_less` | 输出 | 1 | 指示完整差值小于比较目标。 |

### `conv_tile_low_flag_select`

无参数。输入 `i_high_borrow[1:0]`、`i_high_top[1:0]` 为两种低段借位条件的高段结果，`i_low_borrow` 为选择位，`i_columns_nonzero` 表示显式列数；输出 `o_borrow = i_high_borrow[i_low_borrow]`，`o_default_allows = i_columns_nonzero || i_high_top[i_low_borrow]`。

| 信号 | 方向 | 位宽或类型 | 作用 |
|---|---|---|---|
| `i_high_borrow` | 输入 | `[1:0]` | 两种低段借位条件下的高段借位。 |
| `i_high_top` | 输入 | `[1:0]` | 两种低段借位条件下的高段差值最高位。 |
| `i_low_borrow` | 输入 | 1 | 低段减法的借位，也是高段结果选择位。 |
| `i_columns_nonzero` | 输入 | 1 | 指示输入列数非零。 |
| `o_borrow` | 输出 | 1 | 给出选中的高段借位。 |
| `o_default_allows` | 输出 | 1 | 指示显式列数非零或选中的差值最高位为一。 |
