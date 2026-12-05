# `conv_descriptor_bounds`

[卷积模块总览](../conv.md) · [描述符模块](conv_im2col_descriptor.md)

## 功能与时序

模块检查描述符的空间行范围、累加起点以及通道组内的列范围。`u_extent` 产生空间行和累加范围标志。`p_tile_count_w < 16` 时，`g_incoming_group_range.u_fits` 计算通道组余量，并由参数决定是否使用保存的高段关系；否则直接比较列数与 32 位通道组余量。所有输出均为组合逻辑，无时钟、复位或握手端口。

![描述符范围检查](../figures/conv/descriptor-bounds.png)

图中下方路径对应 `p_tile_count_w < 16`。图源：[descriptor-bounds.drawio](../figures/conv/descriptor-bounds.drawio)。

## 实例层次

![conv_descriptor_bounds 实例层次](../figures/conv/hierarchy/conv_descriptor_bounds.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_bounds.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/range/bounds/conv_descriptor_bounds.sv`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_tile_p0` | 输入 | `[31:0]` | 描述符的空间起点。 |
| `i_tile_q0` | 输入 | `[31:0]` | 描述符的累加起点。 |
| `i_tile_rows` | 输入 | `[p_rw-1:0]` | 描述符包含的有效行数。 |
| `i_reduction_len` | 输入 | `[31:0]` | 配置的累加长度。 |
| `i_position_count` | 输入 | `[31:0]` | 配置的空间位置数量。 |
| `i_position_high_minus_one_q` | 输入 | `[p_row_high_w-1:0]` | 空间位置数量高段减一的保存值。 |
| `i_channel` | 输入 | `[15:0]` | 当前分块的组内起始通道。 |
| `i_channel_extended` | 输入 | `[31:0]` | 组内起始通道的扩展值，用于宽列计数分支。 |
| `i_group` | 输入 | `[15:0]` | 当前通道组包含的通道数。 |
| `i_columns` | 输入 | `[p_tile_count_w-1:0]` | 分块列数。 |
| `i_high_relation` | 输入 | `[2:0]` | 已保存的通道与组上限高段关系。 |
| `o_tile_rows_in_range` | 输出 | `1` | 描述符的全部空间行处于有效范围。 |
| `o_tile_q_before_end` | 输出 | `1` | 描述符累加起点小于累加长度。 |
| `o_group_fits` | 输出 | `1` | 分块列范围满足当前通道组余量条件。 |
