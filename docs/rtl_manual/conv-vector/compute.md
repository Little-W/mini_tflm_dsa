# 向量配置与计算

下文的 PE 表示执行乘加等运算的处理单元。限幅表示将结果限制在配置的最小值和最大值之间，超出范围的值取相应边界值。

## 配置检查

### `vector_config_check`

![配置检查接收及尺寸计算](../figures/conv-vector/config-start-flow.png)

图源：[config-start-flow.drawio](../figures/conv-vector/config-start-flow.drawio)；[SVG](../figures/conv-vector/config-start-flow.svg)。空间任务的 `phase` 从 0 至 7，分别保存核位置数、输出位置数、输入像素数、权重字节数、输入字节数、输出字节数及两个坐标范围检查结果。

![配置字段与地址范围检查](../figures/conv-vector/config-range-flow.png)

图源：[config-range-flow.drawio](../figures/conv-vector/config-range-flow.drawio)；[SVG](../figures/conv-vector/config-range-flow.svg)。`range_index` 从 0 至 5 依次选择输出及可能启用的读取范围。启用的范围需要具有非零且可表示的大小、无地址溢出，并且读取范围与输出范围不能重叠。检查完成后 `done` 在 `COMPLETE` 状态有效，下一上升沿返回 `IDLE`。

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

![PE 寄存后的结果选择](../figures/conv-vector/pe-result-select.png)

图源：[pe-result-select.drawio](../figures/conv-vector/pe-result-select.drawio)；[SVG](../figures/conv-vector/pe-result-select.svg)。图示从操作码与操作数已经寄存开始；`i_en=0` 时寄存值保持。

![PE 扩展乘法分支](../figures/conv-vector/pe-extended-select.png)

图源：[pe-extended-select.drawio](../figures/conv-vector/pe-extended-select.drawio)；[SVG](../figures/conv-vector/pe-extended-select.svg)。操作码 5 将 `a`、`b` 均按无符号数相乘；操作码 6 将有符号 `a` 与无符号 `b` 相乘。两条分支均加上已寄存的 `acc`，最后保留低 32 位。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 提供操作数寄存时钟。 |
| `i_en` | 输入 | 1 | 使能操作码与操作数寄存。 |
| `i_op` | 输入 | 3 | 选择乘加、求和、极值或扩展乘法。 |
| `i_a` | 输入 | 有符号 16 位 | 提供第一操作数。 |
| `i_b` | 输入 | 有符号 16 位 | 提供第二操作数。 |
| `i_acc` | 输入 | 有符号 32 位 | 提供累加或极值初值。 |
| `o_result` | 输出 | 有符号 32 位 | 输出当前寄存操作数的计算结果。 |

`clk` 为时钟，`i_en` 为输入寄存使能，`i_op[2:0]` 为操作码，`i_a` 和 `i_b` 为有符号 16 位操作数，`i_acc` 为有符号 32 位初值，`o_result` 为有符号 32 位结果。`i_en` 有效的上升沿保存操作码及操作数，之后由组合逻辑输出结果；没有复位和有效位端口。操作码 0 为有符号乘加，1 将乘数 `b` 保存为 1 后执行加法，2、3 分别选择 `a` 与 `acc` 的最大值和最小值。操作码 4 使用有符号乘加；操作码 5 将 `a`、`b` 均按无符号数相乘，操作码 6 将有符号 `a` 与无符号 `b` 相乘，两者均加上已保存的 `acc`；其他值返回 `acc`。结果保留低 32 位。`p_accumulator_preselected=0` 时，操作码 4、5、6 将 `acc` 保存为零；`p_accumulator_preselected=1` 时保存 `i_acc`。`ENABLE_EXTENDED_MULTIPLY=0` 时操作码 5 和 6 输出零。

### `vector_reduce_alu`

![求和与极值结果选择](../figures/conv-vector/reduce-select.png)

图源：[reduce-select.drawio](../figures/conv-vector/reduce-select.drawio)；[SVG](../figures/conv-vector/reduce-select.svg)。`min` 和 `max` 表示有符号的 `i_lhs` 与 `i_rhs` 极值；同时请求时 `i_min` 优先，加法保留低 32 位。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 保留时钟接口。 |
| `i_lhs` | 输入 | 有符号 32 位 | 提供当前累计值或极值。 |
| `i_rhs` | 输入 | 有符号 32 位 | 提供本次计算的操作数。 |
| `i_max` | 输入 | 1 | 选择两个输入中的最大值。 |
| `i_min` | 输入 | 1 | 选择两个输入中的最小值，优先于 `i_max`。 |
| `o_result` | 输出 | 有符号 32 位 | 输出求和或极值计算的组合结果。 |

`i_lhs`、`i_rhs` 为有符号 32 位输入，`i_max`、`i_min` 选择极值，`o_result` 为组合输出；`clk` 为保留接口。两种极值选择同时有效时，最小值优先。均无效时执行 32 位加法并舍弃进位。

### `vector_round_shift`

![最近偶数舍入结果选择](../figures/conv-vector/round-shift-select.png)

图源：[round-shift-select.drawio](../figures/conv-vector/round-shift-select.drawio)；[SVG](../figures/conv-vector/round-shift-select.svg)。图示输入位均为确定值时的舍入选择；`shift32[1]` 为保护位，`shift32[0]` 汇总更低舍弃位，`shift32[2]` 为商的最低位。递增保留低 64 位，`floor_value` 始终提供未递增的算术右移结果。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 提供可选寄存级的时钟。 |
| `value` | 输入 | 有符号 64 位 | 提供待右移数值。 |
| `amount` | 输入 | 6 | 指定右移位数。 |
| `result` | 输出 | 有符号 64 位 | 输出最近偶数舍入结果。 |
| `floor_value` | 输出 | 有符号 64 位 | 输出算术右移的向下取整值。 |

`value` 为有符号 64 位输入，`amount[5:0]` 为右移位数；`floor_value` 是算术右移后的向下取整值，`result` 是最近偶数舍入值。`REGISTER_INPUT` 和 `REGISTER_MIDDLE` 分别控制输入和移位中间结果是否在 `clk` 上升沿寄存。两者关闭时结果为组合输出；每启用一个寄存级增加一个时钟边界。模块没有复位和握手信号。

### `vector_scalar_multiplier`

![标量乘法器的实例端口连接](../figures/conv-vector/scalar-multiplier-ports.png)

图源：[scalar-multiplier-ports.drawio](../figures/conv-vector/scalar-multiplier-ports.drawio)；[SVG](../figures/conv-vector/scalar-multiplier-ports.svg)。实例的 `i_en` 固定为 1，每个上升沿都接收输入。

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

![量化加法限幅结果选择](../figures/conv-vector/activation-add-select.png)

图源：[activation-add-select.drawio](../figures/conv-vector/activation-add-select.drawio)；[SVG](../figures/conv-vector/activation-add-select.svg)。图示 `o_result[1]` 的选择顺序；偏移候选、输入范围标志和限幅配置在前一上升沿保存，`below_minimum` 与 `above_maximum` 由已保存数据组合产生。`adjusted_value` 以有符号数扩展至 32 位。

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
