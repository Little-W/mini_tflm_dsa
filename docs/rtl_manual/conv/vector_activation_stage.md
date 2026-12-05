# `vector_activation_stage`

本节同时说明 `vector_activation_clamp` 和 `vector_activation_stage`。限幅表示将结果限制在配置的最小值和最大值之间：小于下限时取下限，大于上限时取上限，其余值保持不变。

[卷积模块总览](../conv.md)

## 功能与时序

两者均提供量化、量化加法、二次幂平均池化及通用平均池化四路限幅结果，依次输出到 `o_result[0]` 至 `o_result[3]`。输入包括舍入数值、平均池化结果、`cfg_output_offset`、`cfg_minimum` 和 `cfg_maximum`。`vector_activation_clamp` 在时钟上升沿保存量化路径的偏移前阈值，其余路径组合输出。`vector_activation_stage` 例化 `u_base`，并在时钟上升沿保存量化加法的偏移候选与范围配置，再组合产生加法限幅结果；其余三路来自 `u_base`。

## 逐信号接口

来源：`rtl/npu/conv/vector/activation/vector_activation_stage.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 保存偏移候选和限幅配置的工作时钟 |
| `i_quantized_value` | 输入 | `[63:0]` | 当前本地量化已经完成舍入的结果 |
| `i_add_rounding_value` | 输入 | `[63:0]` | 当前舍入输出，在边沿后进入量化加法限幅阶段 |
| `i_average_floor` | 输入 | `[7:0]` | 二次幂平均池化向下取整的低八位值 |
| `i_average_rounded` | 输入 | `[7:0]` | 二次幂平均池化最近偶数舍入的低八位值 |
| `i_average_divided` | 输入 | `[8:0]` | 通用平均池化完成符号恢复的九位值 |
| `cfg_output_offset` | 输入 | `[31:0]` | 输出零点偏移，使用低八位有符号值 |
| `cfg_minimum` | 输入 | `[31:0]` | 当前结果对应的完整激活下限 |
| `cfg_maximum` | 输入 | `[31:0]` | 当前结果对应的完整激活上限 |
| `o_result` | 输出 | `[3:0] [31:0]` | 量化、量化加法、二次幂平均池化与通用平均池化的完整结果 |
