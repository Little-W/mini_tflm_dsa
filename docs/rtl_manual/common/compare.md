# 通用比较模块

[返回通用模块索引](../common.md)

## `add_equal`

![add_equal 结构](../figures/common/add-equal-path.png)

[可编辑的相邻位比较图](../figures/common/add-equal-path.drawio)。图示 `p_late_carry=0`；上、下路径根据 `p_preserve_bits` 在生成时选择，两者均为组合逻辑。上支路每六位调用一个 `add_equal_reduce`，再归并 `group_equal`。

源码：`rtl/common/compare/add_equal.sv`。比较 `(i_a+i_b+i_carry_in) mod 2^p_width` 与 `i_target`。`p_width=32`；`p_preserve_bits=0` 默认使用组合表达式，为 1 时选择各位独立子模块结构；`p_keep_bits=p_preserve_bits` 控制位结果保留；`p_keep_groups=0` 控制六位组结果保留；`p_late_carry=0` 控制最低位进位的末级归并；`p_bit_hierarchy=0` 控制位比较实例的层次保留。

| 信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `i_a` | 输入 | `p_width` | 第一个加数 |
| `i_b` | 输入 | `p_width` | 第二个加数 |
| `i_target` | 输入 | `p_width` | 目标值 |
| `i_carry_in` | 输入 | 1 | 最低位输入进位 |
| `o_equal` | 输出 | 1 | 定宽和等于目标 |

## `add_equal_bit` 与 `add_equal_reduce`

源码：`rtl/common/compare/add_equal_bit.sv` 和 `rtl/common/compare/add_equal_reduce.sv`。前者检查当前位与前一位的关系，`p_first=0` 为默认值，设为 1 时表示最低位并使用外部进位；后者对输入做与归并，`p_width=6` 指定输入宽度。

| 模块及信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `add_equal_bit.i_a` | 输入 | 2 | 前一位及当前位的第一个加数 |
| `add_equal_bit.i_b` | 输入 | 2 | 前一位及当前位的第二个加数 |
| `add_equal_bit.i_target` | 输入 | 2 | 前一位及当前位的目标值 |
| `add_equal_bit.i_carry_in` | 输入 | 1 | 最低位输入进位 |
| `add_equal_bit.o_equal` | 输出 | 1 | 当前位关系成立 |
| `add_equal_reduce.i_equal` | 输入 | `p_width` | 各位或各组比较结果 |
| `add_equal_reduce.o_equal` | 输出 | 1 | 所有输入均有效 |

## `parallel_equal`

源码：`rtl/common/compare/parallel_equal.sv`。按三位分组比较并归并。`p_width=32` 为操作数宽度；确定的不等位使结果为零，其他未知情况按四态逻辑传播。

| 信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `i_a` | 输入 | `p_width` | 第一个比较操作数 |
| `i_b` | 输入 | `p_width` | 第二个比较操作数 |
| `o_equal` | 输出 | 1 | 对应位均相等 |

## `parallel_unsigned_compare`

![parallel_unsigned_compare 结构](../figures/common/parallel-compare-tree.png)

[可编辑的分组比较图](../figures/common/parallel-compare-tree.drawio)。图示二值输入的分组实现；归并层是组合逻辑，并非逐周期状态。

源码：`rtl/common/compare/parallel_unsigned_compare.sv`。按最多三位产生局部小于和相等结果，再按三叉树归并；定义 `XILINX_FPGA` 且满足宽度条件时可选择 `unsigned_compare` 算术路径。`p_width=32`；`p_preserve_groups=0` 控制分组节点保留；`p_infer_arithmetic=1` 允许 FPGA 算术路径；`p_preserve_equal_output=1`、`p_preserve_partial_less=1`、`p_preserve_leaf_less='1` 分别控制相关相等节点、单个位小于节点和逐组小于节点的保留。

| 信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `i_a` | 输入 | `p_width` | 第一个无符号比较操作数 |
| `i_b` | 输入 | `p_width` | 第二个无符号比较操作数 |
| `o_less` | 输出 | 1 | `i_a < i_b` |
| `o_equal` | 输出 | 1 | `i_a == i_b` |

## `parallel_unsigned_compare_leaf` 与 `parallel_unsigned_compare_merge`

源码：`rtl/common/compare/parallel_unsigned_compare_leaf.sv` 和 `rtl/common/compare/parallel_unsigned_compare_merge.sv`。前者计算一个无符号位段的关系，`p_width=3`；后者按高位优先级合并局部关系，`p_count=3`，索引较大的组代表更高有效位。

| 模块及信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `parallel_unsigned_compare_leaf.i_a` | 输入 | `p_width` | 局部第一个无符号操作数 |
| `parallel_unsigned_compare_leaf.i_b` | 输入 | `p_width` | 局部第二个无符号操作数 |
| `parallel_unsigned_compare_leaf.o_less` | 输出 | 1 | 局部第一个操作数小于第二个操作数 |
| `parallel_unsigned_compare_leaf.o_equal` | 输出 | 1 | 两个局部操作数相等 |
| `parallel_unsigned_compare_merge.i_less` | 输入 | `p_count` | 各组小于比较结果 |
| `parallel_unsigned_compare_merge.i_equal` | 输入 | `p_count` | 各组相等比较结果 |
| `parallel_unsigned_compare_merge.o_less` | 输出 | 1 | 合并后的无符号小于结果 |
| `parallel_unsigned_compare_merge.o_equal` | 输出 | 1 | 所有组均相等 |

## `unsigned_compare`

![unsigned_compare 结构](../figures/common/unsigned-compare-groups.png)

[可编辑的分组关系图](../figures/common/unsigned-compare-groups.drawio)。图示输入已知时的普通分组实现；每个低位组仅在其所有高位组相等时参与小于结果。

源码：`rtl/common/compare/unsigned_compare.sv`。以八位为组比较无符号数，最高的不相等分组决定大小。`p_width=32`；`p_split_compare=1` 允许在定义 `XILINX_FPGA` 且 `24 <= p_width <= 46` 时使用两段差值实现。

| 信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `i_a` | 输入 | `p_width` | 第一个无符号比较操作数 |
| `i_b` | 输入 | `p_width` | 第二个无符号比较操作数 |
| `o_less` | 输出 | 1 | `i_a` 小于 `i_b` 时有效 |
| `o_equal` | 输出 | 1 | `i_a` 等于 `i_b` 时有效 |

## `unsigned_sum_le`

源码：`rtl/common/compare/unsigned_sum_le.sv`。判断无符号完整和 `i_a+i_b <= i_limit`，包括加法最高进位。`p_width=16` 为各输入位宽，`p_group_width=3` 为进位归并组宽。

| 信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `i_a` | 输入 | `p_width` | 第一个无符号加数 |
| `i_b` | 输入 | `p_width` | 第二个无符号加数 |
| `i_limit` | 输入 | `p_width` | 上限 |
| `o_within` | 输出 | 1 | 完整和值不超过上限 |
