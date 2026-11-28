# 向量配置与计算

## 配置检查

### `vector_config_check`

![配置检查处理顺序](../figures/conv-vector/config-check.png)

图源：[config-check.drawio](../figures/conv-vector/config-check.drawio)。

`clk` 为时钟，`rst_n` 为低有效异步复位；`start` 请求开始配置检查，`ready` 表示空闲，`done` 在完成状态有效，`error` 指示检查失败。`cfg` 为 `vector_engine_pkg::vector_engine_cfg_t` 配置，调用方在检查完成前保持其稳定。`i_input_range` 选择 `o_read_end` 的读取范围用途。输出 `kernel_count`、`position_count` 为核位置数和输出空间位置数；`input_bytes`、`output_bytes`、`weight_bytes` 为对应字节数；`o_read_end[4]` 为四个读取范围的右端点，端点不包含在范围内。`TILE`、`MAX_TAPS`、`POOL_MAX_TAPS` 分别限制向量分块和核位置数量。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 提供配置检查工作时钟。 |
| `rst_n` | 输入 | 1 | 提供低有效复位。 |
| `start` | 输入 | 1 | 启动配置检查。 |
| `i_input_range` | 输入 | 1 | 选择输入张量读取区间。 |
| `cfg` | 输入 | `$bits(vector_engine_cfg_t)` | 提供待检查配置。 |
| `ready` | 输出 | 1 | 指示可接收配置检查请求。 |
| `done` | 输出 | 1 | 指示配置检查完成。 |
| `error` | 输出 | 1 | 指示配置检查失败。 |
| `kernel_count` | 输出 | 32 | 返回卷积核或池化窗口位置数。 |
| `position_count` | 输出 | 32 | 返回输出图像空间位置数。 |
| `input_bytes` | 输出 | 64 | 返回输入数据字节数。 |
| `output_bytes` | 输出 | 64 | 返回输出数据字节数。 |
| `weight_bytes` | 输出 | 64 | 返回深度卷积权重字节数。 |
| `o_read_end` | 输出 | 33 位 × 4 | 返回四个读取区间不包含的右端点。 |

在空闲状态的上升沿接收 `start`。空间任务依次计算核大小、输出位置数、输入像素数、权重及输入输出字节数，并检查最后的输出坐标；其他向量任务直接计算输入和输出长度。随后检查字段、对齐、尺寸、地址溢出以及读取范围与输出范围的重叠。成功或失败均进入 `COMPLETE`，该状态下 `done` 有效，下一上升沿返回空闲。`o_read_end` 在复位、新任务开始或错误完成时清零，调用方在成功完成后使用。

## 运算辅助模块

### `vector_pe`

![PE 的寄存和组合运算](../figures/conv-vector/pe.png)

图源：[pe.drawio](../figures/conv-vector/pe.drawio)。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 提供操作数寄存时钟。 |
| `i_en` | 输入 | 1 | 使能操作码与操作数寄存。 |
| `i_op` | 输入 | 3 | 选择乘加、求和、极值或扩展乘法。 |
| `i_a` | 输入 | 有符号 16 位 | 提供第一操作数。 |
| `i_b` | 输入 | 有符号 16 位 | 提供第二操作数。 |
| `i_acc` | 输入 | 有符号 32 位 | 提供累加或极值初值。 |
| `o_result` | 输出 | 有符号 32 位 | 输出当前寄存操作数的计算结果。 |

`clk` 为时钟，`i_en` 为输入寄存使能，`i_op[2:0]` 为操作码，`i_a` 和 `i_b` 为有符号 16 位操作数，`i_acc` 为有符号 32 位初值，`o_result` 为有符号 32 位结果。`i_en` 有效的上升沿保存操作码及操作数，之后由组合逻辑输出结果；没有复位和有效位端口。操作码 0 为乘加，1 为加法，2 为最大值，3 为最小值，4 为有符号乘法，5 为无符号乘法，6 为有符号乘无符号乘法，其他值返回累加初值。结果保留低 32 位。`ENABLE_EXTENDED_MULTIPLY=0` 时操作码 5 和 6 输出零；`p_accumulator_preselected=1` 时直接保存 `i_acc`，调用方负责选择初值。

### `vector_reduce_alu`

![归约单元的组合运算](../figures/conv-vector/reduce.png)

图源：[reduce.drawio](../figures/conv-vector/reduce.drawio)。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 保留时钟接口。 |
| `i_lhs` | 输入 | 有符号 32 位 | 提供当前归约累计值。 |
| `i_rhs` | 输入 | 有符号 32 位 | 提供本次归约操作数。 |
| `i_max` | 输入 | 1 | 选择最大值归约。 |
| `i_min` | 输入 | 1 | 选择最小值归约，优先于 `i_max`。 |
| `o_result` | 输出 | 有符号 32 位 | 输出归约组合结果。 |

`i_lhs`、`i_rhs` 为有符号 32 位输入，`i_max`、`i_min` 选择极值，`o_result` 为组合输出；`clk` 为保留接口。两种极值选择同时有效时，最小值优先。均无效时执行 32 位加法并舍弃进位。

### `vector_round_shift`

![移位和最近偶数舍入](../figures/conv-vector/round-shift.png)

图源：[round-shift.drawio](../figures/conv-vector/round-shift.drawio)。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 提供可选寄存级的时钟。 |
| `value` | 输入 | 有符号 64 位 | 提供待右移数值。 |
| `amount` | 输入 | 6 | 指定右移位数。 |
| `result` | 输出 | 有符号 64 位 | 输出最近偶数舍入结果。 |
| `floor_value` | 输出 | 有符号 64 位 | 输出算术右移的向下取整值。 |

`value` 为有符号 64 位输入，`amount[5:0]` 为右移位数；`floor_value` 是算术右移后的向下取整值，`result` 是最近偶数舍入值。`REGISTER_INPUT` 和 `REGISTER_MIDDLE` 分别控制输入和移位中间结果是否在 `clk` 上升沿寄存。两者关闭时结果为组合输出；每启用一个寄存级增加一个时钟边界。模块没有复位和握手信号。

### `vector_scalar_multiplier`

![标量乘法器](../figures/conv-vector/scalar-multiplier.png)

图源：[scalar-multiplier.drawio](../figures/conv-vector/scalar-multiplier.drawio)。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 提供乘法流水时钟。 |
| `a` | 输入 | 有符号 32 位 | 提供第一乘数。 |
| `b` | 输入 | 有符号 32 位 | 提供第二乘数。 |
| `product` | 输出 | 有符号 64 位 | 输出完整乘积。 |

`a`、`b` 为有符号 32 位输入，`product` 为有符号 64 位输出；模块在 `clk` 上升沿持续驱动内部 `registered_multiplier_s32`，没有使能、复位或握手端口。具体流水延迟由该被例化模块的实现确定。

### `vector_activation_clamp`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 提供量化上下限预处理时钟。 |
| `cfg_output_offset` | 输入 | 有符号 32 位 | 提供输出零点偏移。 |
| `cfg_minimum` | 输入 | 有符号 32 位 | 提供激活下限。 |
| `cfg_maximum` | 输入 | 有符号 32 位 | 提供激活上限。 |
| `i_quantized_value` | 输入 | 有符号 64 位 | 提供量化舍入结果。 |
| `i_add_rounded_value` | 输入 | 有符号 64 位 | 提供量化加法舍入结果。 |
| `i_average_floor` | 输入 | 有符号 8 位 | 提供二次幂平均池化向下取整值。 |
| `i_average_rounded` | 输入 | 有符号 8 位 | 提供二次幂平均池化最近偶数舍入值。 |
| `i_average_divided` | 输入 | 有符号 9 位 | 提供通用平均池化除法结果。 |
| `o_result` | 输出 | 32 位 × 4 | 输出四类运算的限幅结果。 |

`clk` 为时钟；`cfg_output_offset`、`cfg_minimum`、`cfg_maximum` 分别为输出偏移和有符号激活范围；`i_quantized_value`、`i_add_rounded_value` 为有符号 64 位量化和加法舍入结果；`i_average_floor`、`i_average_rounded` 为有符号八位的二次幂平均池化向下取整值和最近偶数舍入值；`i_average_divided` 为有符号九位通用平均池化结果。`o_result[0:3]` 依次提供量化、量化加法、二次幂平均池化和通用平均池化结果，每项宽 32 位。

量化路径先在上升沿保存减去偏移后的限幅阈值，随后结合当前量化值和配置形成组合输出，使用时应保证相应配置与量化数据匹配。其余三条路径根据当前输入和配置组合计算；输出偏移采用配置的低八位有符号值。模块没有复位和握手接口。

### `vector_activation_stage`

![激活阶段的主要处理](../figures/conv-vector/activation.png)

图源：[activation.drawio](../figures/conv-vector/activation.drawio)。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 提供偏移候选及限幅配置寄存时钟。 |
| `i_quantized_value` | 输入 | 有符号 64 位 | 提供量化舍入结果。 |
| `i_add_rounding_value` | 输入 | 有符号 64 位 | 提供量化加法舍入结果。 |
| `i_average_floor` | 输入 | 有符号 8 位 | 提供二次幂平均池化向下取整值。 |
| `i_average_rounded` | 输入 | 有符号 8 位 | 提供二次幂平均池化最近偶数舍入值。 |
| `i_average_divided` | 输入 | 有符号 9 位 | 提供通用平均池化除法结果。 |
| `cfg_output_offset` | 输入 | 有符号 32 位 | 提供输出零点偏移。 |
| `cfg_minimum` | 输入 | 有符号 32 位 | 提供激活下限。 |
| `cfg_maximum` | 输入 | 有符号 32 位 | 提供激活上限。 |
| `o_result` | 输出 | 32 位 × 4 | 输出四类运算的限幅结果。 |

`clk`、`cfg_output_offset`、`cfg_minimum`、`cfg_maximum`、`i_quantized_value`、`i_average_floor`、`i_average_rounded`、`i_average_divided` 及 `o_result` 与 `vector_activation_clamp` 对应；`i_add_rounding_value` 提供量化加法舍入结果。输出数组的四个下标含义相同。量化及两条平均池化结果由内部 `vector_activation_clamp` 形成；量化加法路径在上升沿保存偏移后的候选值、限幅配置及范围条件，随后组合生成 `o_result[1]`。模块没有复位和握手接口。
