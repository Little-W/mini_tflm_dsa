# `conv_kernel_step_equal`

[卷积模块总览](../conv.md)

## 功能与时序

将 16 位 `i_base` 加上 3 位有符号 `i_step`，与 16 位 `i_last` 比较，输出 `o_equal`。

时序：组合，比较采用 16 位模加结果。

## 实例层次

![conv_kernel_step_equal 实例层次](../figures/conv/hierarchy/conv_kernel_step_equal.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_kernel_step_equal.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/commit/conv_kernel_step_equal.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_base` | 输入 | `[15:0]` | 提交前保存的卷积核列坐标 |
| `i_step` | 输入 | `[2:0]` | 本次提交的有符号短步长 |
| `i_last` | 输入 | `[15:0]` | 当前配置保存的卷积核末列 |
| `o_equal` | 输出 | `1` | 完整十六位步进结果等于卷积核末列 |
