# `conv_descriptor_qualify`

[卷积模块总览](../conv.md)

## 功能与时序

将 `p_flags` 位 `i_flags` 与 `p_expected` 比较，结合 2 位 `i_window` 和 `p_window_priority` 产生 `o_valid`。

时序：组合。

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/range/conv_descriptor_qualify.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_flags` | 输入 | `[p_flags-1:0]` | 当前候选各项检查条件的结果 |
| `i_window` | 输入 | `[1:0]` | 优先窗口的上下文及匹配条件 |
| `o_valid` | 输出 | `1` | 当前候选通过全部条件检查 |
