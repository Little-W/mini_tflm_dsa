# 计算阵列 RTL

## 范围和层次

`rtl/npu/compute` 包含计算核心、权重驻留脉动阵列、计算单元以及向量加法辅助模块。`compute_core` 直接例化 `bias_mux`、`ws_systolic_array` 和位于 `buffers` 目录的 `ps_buffer`；`ws_systolic_array` 例化 `SIZE × SIZE` 个 `ws_systolic_cell`。`registered_vector_add` 和 `select_add` 是独立模块，未由 `compute_core` 直接例化。

## `compute_core`

[计算核心](compute/compute_core.md)

## `ws_systolic_array`

[权重驻留脉动阵列](compute/ws_systolic_array.md)

## `ws_systolic_cell`

[脉动阵列计算单元](compute/ws_systolic_cell.md)

## `bias_mux`

[偏置选择模块](compute/bias_mux.md)

## `registered_vector_add`

[寄存向量加法模块](compute/registered_vector_add.md)

## `select_add`

[选择加法模块](compute/select_add.md)
