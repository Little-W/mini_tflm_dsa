# `conv_coordinate_range`

[卷积模块总览](../conv.md)

## 功能与时序

输入 `p_width` 位 `i_base`、`i_lower`、`i_upper` 与 `i_block_cross`，输出坐标是否位于下界包含、上界不包含的模区间 `o_valid`。

时序：组合；内部 `u_result` 合并上下界条件。

## 实例层次

![conv_coordinate_range 实例层次](../figures/conv/hierarchy/conv_coordinate_range.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_coordinate_range.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/coordinate_range/conv_coordinate_range.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_base` | 输入 | `[p_width-1:0]` | 待检查的模坐标。 |
| `i_lower` | 输入 | `[p_width-1:0]` | 有效坐标区间的包含下界。 |
| `i_upper` | 输入 | `[p_width-1:0]` | 有效坐标区间的不包含上界。 |
| `i_block_cross` | 输入 | `1` | 区间两端位于不同的高位分段。 |
| `o_valid` | 输出 | `1` | 待检查坐标位于有效区间。 |
