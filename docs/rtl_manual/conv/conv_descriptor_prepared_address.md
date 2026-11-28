# `conv_descriptor_prepared_address`

[卷积模块总览](../conv.md)

## 功能与时序

根据 `i_operation` 和核位置步长形成参考地址；输入确定时输出 `i_candidate`，输入含未知值时使用参考运算结果。

时序：组合逻辑。

## 实例层次

![conv_descriptor_prepared_address 实例层次](../figures/conv/hierarchy/conv_descriptor_prepared_address.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_prepared_address.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/commit/conv_descriptor_prepared_address.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_base` | 输入 | `[31:0]` | 按描述符来源选择的地址起点 |
| `i_candidate` | 输入 | `[31:0]` | 并行候选已经完成的首个字节地址 |
| `i_operation` | 输入 | `[9:0]` | 描述符保存的十种地址操作选择 |
| `i_tap_step_bytes` | 输入 | `[31:0]` | 相邻核列之间的字节步长 |
| `i_tap_wrap_bytes` | 输入 | `[31:0]` | 核列回绕时的字节步长 |
| `i_tap_pair_bytes` | 输入 | `[31:0]` | 相邻核行之间的字节步长 |
| `o_address` | 输出 | `[31:0]` | 接收边沿保存的完整首地址 |
