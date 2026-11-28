# `conv_descriptor_extent`

[卷积模块总览](../conv.md)

## 功能与时序

根据 `i_tile_p0`、`i_tile_rows`、`i_position_count` 检查空间范围，根据 `i_tile_q0` 和 `i_reduction_len` 产生 `o_tile_q_before_end`。

时序：组合逻辑。

## 实例层次

![conv_descriptor_extent 实例层次](../figures/conv/hierarchy/conv_descriptor_extent.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_extent.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/range/bounds/conv_descriptor_extent.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_tile_p0` | 输入 | `[31:0]` | 描述符空间起点 |
| `i_tile_q0` | 输入 | `[31:0]` | 描述符归约起点 |
| `i_tile_rows` | 输入 | `[p_rw-1:0]` | 描述符有效行数 |
| `i_reduction_len` | 输入 | `[31:0]` | 当前配置的归约长度 |
| `i_position_count` | 输入 | `[31:0]` | 当前配置的空间位置数量 |
| `i_position_high_minus_one_q` | 输入 | `[p_row_high_w-1:0]` | 位置数量高段减一的保存值 |
| `o_tile_rows_in_range` | 输出 | `1` | 描述符全部行处于有效范围 |
| `o_tile_q_before_end` | 输出 | `1` | 归约起点小于有效归约长度 |
