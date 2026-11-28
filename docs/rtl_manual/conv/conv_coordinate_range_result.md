# `conv_coordinate_range_result`

[卷积模块总览](../conv.md)

## 功能与时序

输入上下界高段匹配、低段先后关系和 `i_block_cross`，输出合并范围标志 `o_valid`。

时序：组合。

## 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/coordinate_range/conv_coordinate_range_result.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_lower_equal` | 输入 | `1` | 当前坐标等于区间下界 |
| `i_upper_equal` | 输入 | `1` | 当前坐标等于区间上界 |
| `i_lower_before` | 输入 | `1` | 当前坐标相对区间下界的先后比较结果 |
| `i_upper_before` | 输入 | `1` | 当前坐标相对区间上界的先后比较结果 |
| `i_block_cross` | 输入 | `1` | 坐标区间跨越当前比较块 |
| `o_valid` | 输出 | `1` | 当前比较对象有效 |
