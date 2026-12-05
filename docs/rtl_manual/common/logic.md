# 通用逻辑模块

[返回通用模块索引](../common.md)

## `all_reduce` 与 `zero_reduce`

源码：`rtl/common/logic/all_reduce.sv` 和 `rtl/common/logic/zero_reduce.sv`。前者检查输入各位是否全为一；后者检查是否全为零。两者 `p_width=6`；后者的 `p_group_width=0` 表示直接归并，非零且小于输入宽度时保留分组零值结果。

| 模块及信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `all_reduce.i_value` | 输入 | `p_width` | 待归并条件 |
| `all_reduce.o_all` | 输出 | 1 | 所有位均为一 |
| `zero_reduce.i_value` | 输入 | `p_width` | 待检查向量 |
| `zero_reduce.o_zero` | 输出 | 1 | 所有位均为零 |

## `onehot_check`

源码：`rtl/common/logic/onehot_check.sv`。按五位检查并以三叉树归并置位数量。`p_width=32`；`p_allow_zero=0` 要求恰有一位置位，为 1 时允许全零。

| 信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `i_value` | 输入 | `p_width` | 待检查向量 |
| `o_valid` | 输出 | 1 | 满足所配置的置位数量 |

## `onehot_mux` 与 `onehot_mux_group`

![onehot_mux 数据位选择路径](../figures/common/onehot-mux-path.png)

[可编辑的选择路径图](../figures/common/onehot-mux-path.drawio)

源码：`rtl/common/logic/onehot_mux.sv` 和 `rtl/common/logic/onehot_mux_group.sv`。按选择位屏蔽候选数据后逐位或归并；多个选择位同时有效时输出所选数据的按位或，全零选择输出零。前者 `p_choices=8`、`p_width=1` 分别指定候选数与每项宽度，`p_preserve_groups=0` 控制分组三路结果的保留；后者 `p_count=3` 为单组候选数。

| 模块及信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `onehot_mux.i_select` | 输入 | `p_choices` | 逐项选择位 |
| `onehot_mux.i_data` | 输入 | `p_choices × p_width` | 打包的候选数据 |
| `onehot_mux.o_data` | 输出 | `p_width` | 选择并归并后的数据 |
| `onehot_mux_group.i_select` | 输入 | `p_count` | 一组候选数据的选择位 |
| `onehot_mux_group.i_data` | 输入 | `p_count` | 一组候选数据位 |
| `onehot_mux_group.o_data` | 输出 | 1 | 单组与或归并结果 |
