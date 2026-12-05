# 通用算术模块

[返回通用模块索引](../common.md)

## `add3_equal`

![add3_equal 值压缩及比较](../figures/common/add3-equal-path.png)

[可编辑的三项和值比较图](../figures/common/add3-equal-path.drawio)

源码：`rtl/common/arithmetic/add3_equal.sv`。将三项加数压缩为两项，再由 `add_equal` 比较模 `2^p_width` 的和。参数 `p_width=32` 指定操作数位宽。

| 信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `i_a` | 输入 | `p_width` | 第一个加数 |
| `i_b` | 输入 | `p_width` | 第二个加数 |
| `i_c` | 输入 | `p_width` | 第三个加数 |
| `i_target` | 输入 | `p_width` | 比较目标 |
| `o_equal` | 输出 | 1 | 定宽和等于目标时有效 |

## `borrow_select_subtract`

源码：`rtl/common/arithmetic/borrow_select_subtract.sv`。按组预计算借位为零和一的结果，再选择实际借位；输入含未知位时输出未知。`p_width=5` 为操作数宽度，`p_group_width=3` 为分组宽度。

| 信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `i_a` | 输入 | `p_width` | 被减数 |
| `i_b` | 输入 | `p_width` | 减数 |
| `o_difference` | 输出 | `p_width+1` | 低位为定宽差值，最高位为最终借位 |

## `conditional_increment`

![conditional_increment 结构](../figures/common/conditional-increment-path.png)

[可编辑的条件加一图](../figures/common/conditional-increment-path.drawio)。图示 `p_native_groups=0` 且输入各位均已知时的数据路径；最低组的 `lower_groups_propagate[0]` 为常数 1，其余组由低位组的传播条件归并。图中位 `k` 的进位条件为 `i_enable & lower_groups_propagate[group] & local_propagate`。输入包含未知位时，输出按 Verilog 加法计算。

源码：`rtl/common/arithmetic/conditional_increment.sv`。计算 `(i_value+i_enable) mod 2^p_width`。`p_width=28` 为数据宽度，`p_group_width=4` 为进位传播分组宽度，`p_native_groups=0` 选择逐位逻辑，为 1 时使用组内定宽加法；实例化 `all_reduce` 归并低位组传播条件。

| 信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `i_value` | 输入 | `p_width` | 输入数值 |
| `i_enable` | 输入 | 1 | 条件加一使能 |
| `o_result` | 输出 | `p_width` | 回绕后的结果 |

## `increment_equal` 与 `increment_equal_pair`

![increment_equal 结构](../figures/common/increment-equal-path.png)

[可编辑的相邻位检查图](../figures/common/increment-equal-path.drawio)

源码分别为 `rtl/common/arithmetic/increment_equal.sv`、`rtl/common/arithmetic/increment_equal_pair.sv`。前者按相邻位实例化后者并归并结果，比较 `(i_a+1) mod 2^p_width` 和 `i_target`。`p_width=16`；`p_preserve_pairs=0` 控制综合保留位对结果；`p_reduce_group_width=0` 表示直接归并，大于零时按该数量的位对分组归并。

| `increment_equal` 信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `i_a` | 输入 | `p_width` | 待加一的操作数 |
| `i_target` | 输入 | `p_width` | 加一结果的比较目标 |
| `o_equal` | 输出 | 1 | 定宽加一结果相等 |

`increment_equal_pair` 的 `p_first=0` 指示是否为最低位对，`p_count=2` 指示本组检查的有效位数，调用处使用 1 或 2。三个输入位依次对应前一位和当前组两位；不存在的位置由调用方补零。

| `increment_equal_pair` 信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `i_a` | 输入 | 3 | 前一位及当前组的操作数位 |
| `i_target` | 输入 | 3 | 前一位及当前组的目标位 |
| `o_equal` | 输出 | 1 | 本组一致性结果 |

## `parallel_prefix_add`

![parallel_prefix_add 结构](../figures/common/prefix-add-groups.png)

[可编辑的分组前缀加法图](../figures/common/prefix-add-groups.drawio)。图示普通分组实现；上下两条路径中的 `group_carry` 为同一信号，所有归并和加法均为组合逻辑。

源码：`rtl/common/arithmetic/parallel_prefix_add.sv`。计算 `{o_carry,o_sum}=i_a+i_b+i_carry`。默认结构按组形成产生和传播条件以及组间前缀；综合条件下可选择分段运算。`p_width=32`，`p_group_width=8`；`p_preserve_groups=0` 控制保留分组节点及前缀结构；`p_carry_select_width=0` 为综合时进位选择低段宽度；`p_dsp_split_width=0` 为综合时原生算术低段宽度；`p_parallel_high_prefix=0` 控制分段算术高段并行修正；`p_keep_carry=1` 控制末组仅用于输出进位的节点保留；`p_preserve_grouped_unknowns=0` 控制满足源码条件时的未知值参考计算；`p_direct_subtract=0` 控制综合时符合条件的直接减法路径。分段优化受 `SYNTHESIS` 和源码中的宽度条件限制。

| 信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `i_a` | 输入 | `p_width` | 第一个加数 |
| `i_b` | 输入 | `p_width` | 第二个加数 |
| `i_carry` | 输入 | 1 | 输入进位 |
| `o_sum` | 输出 | `p_width` | 低位和值 |
| `o_carry` | 输出 | 1 | 最高进位 |

## `parallel_prefix_high_group`

源码：`rtl/common/arithmetic/parallel_prefix_high_group.sv`。根据低位组传播条件对本组原始和或差进行进位或借位修正。`p_bits=4` 为本组宽度，`p_groups=1` 为低位完整组数量，`p_borrow_mode=0` 选择进位修正，为 1 时选择借位修正。

| 信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `i_groups` | 输入 | `p_groups` | 低位组传播条件 |
| `i_sum` | 输入 | `p_bits` | 未修正的组内值 |
| `i_carry` | 输入 | 1 | 低段进位或借位 |
| `i_invert` | 输入 | 1 | 加法模式下的进位编码极性修正 |
| `o_sum` | 输出 | `p_bits` | 修正后的组内值 |

## `parallel_prefix_native_sums` 与 `parallel_prefix_native_differences`

源码分别为 `rtl/common/arithmetic/parallel_prefix_native_sums.sv` 和 `rtl/common/arithmetic/parallel_prefix_native_differences.sv`。两个模块均并行计算两个独立位段的定宽运算。`p_low_width=17`、`p_high_width=17` 指定低段与高段位宽；需要保留段进位或借位时由调用方扩展操作数。

| `parallel_prefix_native_sums` 信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `i_low_a` | 输入 | `p_low_width` | 低段第一个加数 |
| `i_low_b` | 输入 | `p_low_width` | 低段第二个加数 |
| `i_high_a` | 输入 | `p_high_width` | 高段第一个加数 |
| `i_high_b` | 输入 | `p_high_width` | 高段第二个加数 |
| `o_low_sum` | 输出 | `p_low_width` | 低段定宽和值 |
| `o_high_sum` | 输出 | `p_high_width` | 高段定宽和值 |

| `parallel_prefix_native_differences` 信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `i_low_a` | 输入 | `p_low_width` | 低段被减数 |
| `i_low_b` | 输入 | `p_low_width` | 低段减数 |
| `i_high_a` | 输入 | `p_high_width` | 高段被减数 |
| `i_high_b` | 输入 | `p_high_width` | 高段减数 |
| `o_low_difference` | 输出 | `p_low_width` | 低段定宽差值 |
| `o_high_difference` | 输出 | `p_high_width` | 高段定宽差值 |
