# `conv_descriptor_commit`

[卷积模块总览](../conv.md)

## 功能与时序

接收两份 `p_prepared_tile_width` 位打包描述符、卷积配置、33 位或 `p_coord_w` 位坐标位移和 32 位步长，输出同宽 `o_committing_tile_packed` 及 2 位 `o_coordinate_valid`。

时序：组合；按参数选择准备描述符或当前描述符及地址计算。

## 实例层次

![conv_descriptor_commit 实例层次](../figures/conv/hierarchy/conv_descriptor_commit.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_commit.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/commit/conv_descriptor_commit.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_prepared_tile_packed` | 输入 | `[p_prepared_tile_width-1:0]` | 已保存的待提交描述符 |
| `i_preparing_tile_packed` | 输入 | `[p_prepared_tile_width-1:0]` | 当前周期准备的描述符 |
| `i_c` | 输入 | `$bits(conv_im2col_pkg::conv_cfg_t)` | 当前卷积配置 |
| `i_row_wrap_dx` | 输入 | `[32:0]` | 输出行回绕的水平坐标增量 |
| `i_tap_wrap_dx` | 输入 | `[32:0]` | 卷积核回绕的水平坐标增量 |
| `i_tap_wrap_pixels` | 输入 | `[32:0]` | 卷积核回绕的像素增量 |
| `i_tap_pair_dx` | 输入 | `[p_coord_w-1:0]` | 相邻核行之间的水平坐标增量 |
| `i_tap_pair_pixels` | 输入 | `[31:0]` | 相邻核行之间的像素增量 |
| `i_tap_step_bytes` | 输入 | `[31:0]` | 相邻核列的字节步长 |
| `i_tap_wrap_bytes` | 输入 | `[31:0]` | 核列回绕的字节步长 |
| `i_tap_pair_bytes` | 输入 | `[31:0]` | 相邻核行之间的字节步长 |
| `i_ix` | 输入 | `[p_coord_w-1:0]` | 当前提交位置的水平坐标 |
| `i_iy` | 输入 | `[p_coord_w-1:0]` | 当前提交位置的垂直坐标 |
| `i_last_kernel_col_q` | 输入 | `[15:0]` | 卷积核末列的保存值 |
| `i_active_columns` | 输入 | `[p_tile_count_w-1:0]` | 提交描述符的有效归约列数 |
| `i_next_group` | 输入 | `[32:0]` | 下一通道组的归约位置 |
| `i_skip_group` | 输入 | `[32:0]` | 跳过一个通道组的归约位置 |
| `o_committing_tile_packed` | 输出 | `[p_prepared_tile_width-1:0]` | 完成操作计算的提交描述符 |
| `o_coordinate_valid` | 输出 | `[1:0]` | 当前提交坐标分别处于有效宽度和高度内 |
