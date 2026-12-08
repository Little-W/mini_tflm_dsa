# 计算阵列 RTL

## 范围和层次

`rtl/npu/compute` 包含计算核心、权重驻留脉动阵列、计算单元以及向量加法辅助模块。在层次关系上，`compute_core` 直接例化 `bias_mux`、`ws_systolic_array` 以及位于 `buffers` 目录的 `ps_buffer`，而 `ws_systolic_array` 则例化 `SIZE × SIZE` 个 `ws_systolic_cell`；此外，`registered_vector_add` 与 `select_add` 属于独立模块，未由 `compute_core` 直接例化，已合并至[独立向量加法辅助模块](compute/vector_add_helpers.md)。

## `compute_core`

[计算核心](compute/compute_core.md)

## `ws_systolic_array`

[权重驻留脉动阵列](compute/ws_systolic_array.md)

## `ws_systolic_cell`

[脉动阵列计算单元](compute/ws_systolic_cell.md)

## `bias_mux`

[偏置选择模块](compute/compute_core.md#bias_mux)

## `registered_vector_add`

[寄存向量加法模块](compute/vector_add_helpers.md#registered_vector_add)

## `select_add`

[选择加法模块](compute/vector_add_helpers.md#select_add)
