# `conv_output_width_nonzero`

[卷积模块总览](../conv.md)

## 功能与时序

检查 16 位 `i_width` 是否非零，输出 `o_nonzero`。

时序：组合。

## 实例层次

![conv_output_width_nonzero 实例层次](../figures/conv/hierarchy/conv_output_width_nonzero.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_output_width_nonzero.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/conv_output_width_nonzero.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_width` | 输入 | `[15:0]` | 输出图像的完整十六位宽度 |
| `o_nonzero` | 输出 | `1` | 输出宽度至少包含一个有效置位 |
