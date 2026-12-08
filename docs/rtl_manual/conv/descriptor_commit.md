# im2col 描述符提交与地址步进

[返回卷积模块索引](index.md)

本页汇总 `rtl/npu/conv/im2col/descriptor/commit` 下的描述符提交、步进累加、填充选择与卷积核步进比较子模块。

## 包含模块

- [`conv_descriptor_commit`](#conv_descriptor_commit)
- [`conv_descriptor_add`](#conv_descriptor_add)
- [`conv_descriptor_address_add`](#conv_descriptor_address_add)
- [`conv_descriptor_group_steps`](#conv_descriptor_group_steps)
- [`conv_descriptor_padding_select`](#conv_descriptor_padding_select)
- [`conv_descriptor_prepared_address`](#conv_descriptor_prepared_address)
- [`conv_kernel_step_equal`](#conv_kernel_step_equal)

## `conv_descriptor_commit`

[卷积模块总览](../conv.md)

### 功能与时序

接收两份 `p_prepared_tile_width` 位打包描述符、卷积配置、33 位或 `p_coord_w` 位坐标位移和 32 位步长，输出同宽 `o_committing_tile_packed` 及 2 位 `o_coordinate_valid`。

时序：组合；按参数选择准备描述符或当前描述符及地址计算。

### 实例层次

![conv_descriptor_commit 实例层次](../figures/conv/hierarchy/conv_descriptor_commit.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_commit.drawio)

### 逐信号接口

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
| `i_active_columns` | 输入 | `[p_tile_count_w-1:0]` | 提交描述符的有效累加列数 |
| `i_next_group` | 输入 | `[32:0]` | 下一通道组的累加位置 |
| `i_skip_group` | 输入 | `[32:0]` | 跳过一个通道组的累加位置 |
| `o_committing_tile_packed` | 输出 | `[p_prepared_tile_width-1:0]` | 完成操作计算的提交描述符 |
| `o_coordinate_valid` | 输出 | `[1:0]` | 当前提交坐标分别处于有效宽度和高度内 |

## `conv_descriptor_add`

[卷积模块总览](../conv.md)

### 功能与时序

`i_a`、`i_b` 和 `o_sum` 均为 `p_width` 位，`i_carry` 为输入进位，输出定宽模加结果。

时序：组合。

### 实例层次

![conv_descriptor_add 实例层次](../figures/conv/hierarchy/conv_descriptor_add.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_add.drawio)

### 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/commit/conv_descriptor_add.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_a` | 输入 | `[p_width-1:0]` | 第一个定宽操作数 |
| `i_b` | 输入 | `[p_width-1:0]` | 第二个定宽操作数 |
| `i_carry` | 输入 | `1` | 最低位输入进位 |
| `o_sum` | 输出 | `[p_width-1:0]` | 保留完整位宽的模加法结果 |

## `conv_descriptor_address_add`

[卷积模块总览](../conv.md)

### 功能与时序

以 `p_width` 位 `i_a`、`i_b` 和 `i_carry` 计算 `p_width` 位地址 `o_sum`。

时序：组合。

### 实例层次

![conv_descriptor_address_add 实例层次](../figures/conv/hierarchy/conv_descriptor_address_add.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_address_add.drawio)

### 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/commit/conv_descriptor_address_add.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_a` | 输入 | `[p_width-1:0]` | 已保存的地址基值 |
| `i_b` | 输入 | `[p_width-1:0]` | 本次提交的地址增量 |
| `i_carry` | 输入 | `1` | 最低位输入进位 |
| `o_sum` | 输出 | `[p_width-1:0]` | 提交阶段的完整定宽地址 |

## `conv_descriptor_group_steps`

[卷积模块总览](../conv.md)

### 功能与时序

输入 32 位 `i_reduction` 和 16 位 `i_group_channels`，分别输出增加一组和两组后的 33 位 `o_next_group`、`o_skip_group`。

时序：组合。

### 实例层次

![conv_descriptor_group_steps 实例层次](../figures/conv/hierarchy/conv_descriptor_group_steps.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_group_steps.drawio)

### 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/commit/conv_descriptor_group_steps.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_reduction` | 输入 | `[31:0]` | 当前描述符的累加起点 |
| `i_group_channels` | 输入 | `[15:0]` | 每个通道组包含的通道数 |
| `o_next_group` | 输出 | `[32:0]` | 下一通道组的完整累加位置 |
| `o_skip_group` | 输出 | `[32:0]` | 跳过一个通道组的完整累加位置 |

## `conv_descriptor_padding_select`

[卷积模块总览](../conv.md)

### 功能与时序

根据窗口上下文、位置匹配、下一分块、跳核和回绕条件，从 `i_padding` 选择 `o_padding`。

时序：组合逻辑。

### 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/commit/conv_descriptor_padding_select.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_window_context` | 输入 | `1` | 已保存空间窗口适用于输入描述符 |
| `i_position` | 输入 | `[3:0]` | 前一行、后退核列、前进核列和相同核位置的匹配结果 |
| `i_next_tile` | 输入 | `1` | 输入描述符采用下一空间分块的首位置 |
| `i_skip_tap` | 输入 | `1` | 输入描述符跳过一个卷积核位置 |
| `i_same_q` | 输入 | `1` | 输入描述符保持当前累加起点 |
| `i_tap_wrap` | 输入 | `1` | 卷积核列推进时需要换行 |
| `i_padding` | 输入 | `[8:0]` | 原位置、前进、换行、跳步、下一分块和四种窗口的填充结果 |
| `o_padding` | 输出 | `1` | 当前描述符首位置的填充结果 |

## `conv_descriptor_prepared_address`

[卷积模块总览](../conv.md)

### 功能与时序

根据 `i_operation` 和核位置步长形成参考地址；输入确定时输出 `i_candidate`，输入含未知值时使用参考运算结果。

时序：组合逻辑。

### 实例层次

![conv_descriptor_prepared_address 实例层次](../figures/conv/hierarchy/conv_descriptor_prepared_address.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_prepared_address.drawio)

### 逐信号接口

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

## `conv_kernel_step_equal`

[卷积模块总览](../conv.md)

### 功能与时序

将 16 位 `i_base` 加上 3 位有符号 `i_step`，与 16 位 `i_last` 比较，输出 `o_equal`。

时序：组合，比较采用 16 位模加结果。

### 实例层次

![conv_kernel_step_equal 实例层次](../figures/conv/hierarchy/conv_kernel_step_equal.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_kernel_step_equal.drawio)

### 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/commit/conv_kernel_step_equal.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_base` | 输入 | `[15:0]` | 提交前保存的卷积核列坐标 |
| `i_step` | 输入 | `[2:0]` | 本次提交的有符号短步长 |
| `i_last` | 输入 | `[15:0]` | 当前配置保存的卷积核末列 |
| `o_equal` | 输出 | `1` | 完整十六位步进结果等于卷积核末列 |
