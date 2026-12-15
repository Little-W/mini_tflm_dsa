# 重新量化

S8 和 S16 分别表示 8 位和 16 位有符号结果。激活限幅将结果限制在配置的最小值和最大值之间。正向饱和表示计算结果超过可表示的最大值时，输出该最大值。

![量化计算通道的输出选择](../figures/writeback/requant-clamp-flow.png)

图源：[requant-clamp-flow.drawio](../figures/writeback/requant-clamp-flow.drawio) · [SVG](../figures/writeback/requant-clamp-flow.svg)。该图展示 `requant_compute_lane` 在 `i_clear=0` 且 `i_en=1` 的上升沿如何同时选择 S8 与 S16 输出。激活边界比较具有优先级；选择边界时分别截取对应位宽的低位，否则按各自的整数范围饱和。复位或 `i_clear` 清零输出；`i_en=0` 时保持寄存值。分时缓存仅在 `p_compute_lanes < VLEN` 时实例化；并行配置直接送入计算通道。参数装载通过独立 DMA 读取接口运行。

### `vec_requant`

源码：[vec_requant.sv](../../../rtl/npu/writeback/requant/vec_requant.sv)。模块支持整张量或逐通道乘数与移位参数，并按配置产生 S8 和可选 S16 结果。

`init_cfg` 保存量化常量、激活范围、张量尺寸和复用数量；`cfg_per_channel` 选择参数模式，`cfg_dataflow_mode` 选择参数排列，`ENABLE_S16 && cfg_s16` 选择 S16。普通输入没有逐行 `ready`，上游须结合参数状态和组容量控制发送。分时路径通过 `i_group_start` 和 `i_group_rows` 预留完整组，`o_group_ready` 表示组容量可用。

参数读取使用 `load_quant_req` 请求资源，`load_quant_granted` 表示授予。`dma_start` 在 `LOAD` 状态、命令有效、无在途突发且获得授予时有效；`dma_raw_valid` 在命令忙时接收 `dma_raw_data`。并行路径中 `i_dw_valid && o_dw_ready` 接收深度卷积请求；分时路径的 `o_dw_ready` 和 `o_dw_valid` 固定为零。各信号的方向、范围和作用列于本章模块端口表。

逐通道参数依次装载乘数和移位量，参数表按当前分块及数据流模式寻址。并行路径的 `o_dw_ready = i_dw_enable && !init_cfg && !in_valid`。普通数据实际进入算术通道的条件为 `in_valid && !i_dw_enable && (!cfg_per_channel_eff || quant_params_valid)`；状态机的行消费条件单独使用 `in_valid && !i_dw_enable`，因此逐通道模式下上游应等待参数有效再发送。并行计算通道的有效位经过七个使能边沿；分时路径以 `VLEN / p_compute_lanes` 个批次处理一行，最后一批结果汇总后寄存 `out_valid`。`init_cfg` 清除计算流水有效状态。

### 计算通道暂停示例

![量化通道使能暂停时序](../figures/writeback/requant-enable-stall.png)

图示 `requant_compute_lane` 的 `i_en` 暂停两拍，假定流水初始为空且 `i_clear` 保持无效。输入在刻度 2 的上升沿采样，第七个使能边沿为刻度 10，随后 `o_valid` 有效。此图展示通道级使能；`vec_requant` 实例将该使能固定为 1。[WaveJSON 源文件](../figures/writeback/requant-enable-stall.json5) · [SVG](../figures/writeback/requant-enable-stall.svg) · [离线交互页面](../figures/writeback/requant-enable-stall.html)。

### 量化运算组件

| 模块及源码 | 接口、功能与周期 |
|---|---|
| [`requant_pkg`](../../../rtl/npu/writeback/requant/requant_pkg.sv) | 定义 `REQUANT_LATENCY = 7`。`requant_prepare_multiplier(value, use_s16)` 对 S16 乘数进行最近偶数舍入并处理正向饱和；`requant_prepare_amount(value, use_s16)` 计算带范围处理的移位量。 |
| [`requant_compute_lane`](../../../rtl/npu/writeback/requant/requant_compute_lane.sv) | `i_valid`、`i_lane_enable`、`i_value`、`i_multiplier`、`i_amount` 输入有效性和算术操作数；`i_s16`、`i_dst_offset`、`i_activation_min/max` 控制输出。`i_en` 推进流水，`i_clear` 清除有效状态；七个使能边沿后 `o_valid` 随 `o_s8/o_s16` 输出。S16 偏移取零；结果按配置边界和对应整数范围裁剪（其中确定值采用符号位与高位检查判断 S16/S8 饱和，含未知位时保留完整比较）。`p_delayed_parameters` 适配延迟一个边沿提供的参数。 |
| [`requant_shift_pipeline`](../../../rtl/npu/writeback/requant/requant_shift_pipeline.sv) | `i_product` 为 64 位有符号乘积，`i_amount` 为移位量。`i_en` 使能两级粗、细算术右移；输出 34 位 `o_quotient` 和最近偶数舍入增量 `o_increment`。 |
| [`requant_round_add`](../../../rtl/npu/writeback/requant/requant_round_add.sv) | 组合计算 `i_a + i_b + i_increment`，输出定宽 `o_sum`；综合路径用于量化商、偏移和舍入位相加。 |
| [`requant_group_buffer`](../../../rtl/npu/writeback/requant/requant_group_buffer.sv) | `i_group_start` 装入预留行数；`o_group_ready` 在待完成行数为零时有效。`i_row_valid` 写入行和结束标志，同步读取后用 `o_row_valid && i_row_ready` 消费；`i_output_valid` 释放一行预留。`i_clear` 清除状态，组启动优先于释放。输入侧没有逐行背压，调用方负责先预留且不超过容量。 |
| [`requant_group_difference`](../../../rtl/npu/writeback/requant/requant_group_difference.sv) | 组合计算 `i_rows + i_inverse_start + 1`，输出 32 位差值及进位。 |
| [`requant_group_last`](../../../rtl/npu/writeback/requant/requant_group_last.sv) | 组合比较 `i_row` 和 `i_last_row`；末块或 `(i_row & i_mask) == i_mask` 时输出 `o_last_group`。 |
| [`requant_load_advance`](../../../rtl/npu/writeback/requant/requant_load_advance.sv) | 组合输出 `i_offset + i_increment` 的 32 位结果；`vec_requant` 的综合路径使用该模块。 |
| [`requant_parameter_last`](../../../rtl/npu/writeback/requant/requant_parameter_last.sv) | 根据参数索引、静态字编号、存储体数量和 `i_limit` 组合产生 `o_last`，供参数尾部写入处理使用。 |

## 模块端口表

位宽保留 RTL 的参数表达式；`signed` 表示有符号元素，非打包数组维度列于元素位宽之后。

<!-- writeback-ports-begin -->

### `requant_compute_lane` 端口

| 端口 | 方向 | 位宽或范围 | 含义 |
|---|---|---|---|
| `clk` | 输入 | `1 位` | 工作时钟 |
| `rst_n` | 输入 | `1 位` | 低有效复位 |
| `i_en` | 输入 | `1 位` | 推进本通道的量化流水寄存器 |
| `i_clear` | 输入 | `1 位` | 清除当前量化流水的有效状态 |
| `i_valid` | 输入 | `1 位` | 当前待量化累加结果有效 |
| `i_lane_enable` | 输入 | `1 位` | 当前通道参与本次量化运算 |
| `i_value` | 输入 | `signed [31:0]` | 待重新量化的有符号 32 位累加值 |
| `i_multiplier` | 输入 | `signed [31:0]` | 本次量化使用的有符号乘数 |
| `i_amount` | 输入 | `[6:0]` | 乘积的总算术右移位数 |
| `i_s16` | 输入 | `1 位` | 当前结果选择 16 位输出格式 |
| `i_dst_offset` | 输入 | `signed [31:0]` | 舍入后加入的输出零点偏移 |
| `i_activation_min` | 输入 | `signed [31:0]` | 当前输出激活的最小允许值 |
| `i_activation_max` | 输入 | `signed [31:0]` | 当前输出激活的最大允许值 |
| `o_valid` | 输出 | `1 位` | 当前量化流水输出有效 |
| `o_s8` | 输出 | `signed [7:0]` | 裁剪后的 8 位有符号量化结果 |
| `o_s16` | 输出 | `signed [15:0]` | 裁剪后的 16 位有符号量化结果 |

### `requant_group_buffer` 端口

| 端口 | 方向 | 位宽或范围 | 含义 |
|---|---|---|---|
| `clk` | 输入 | `1 位` | 工作时钟 |
| `rst_n` | 输入 | `1 位` | 低有效复位 |
| `i_clear` | 输入 | `1 位` | 清除当前缓存占用和分组预留状态 |
| `i_group_start` | 输入 | `1 位` | 为新的输出分组预留完整缓存空间 |
| `i_group_rows` | 输入 | `[31:0]` | 新输出分组需要保存的结果行数 |
| `o_group_ready` | 输出 | `1 位` | 缓存可为下一完整输出分组预留空间 |
| `i_row_valid` | 输入 | `1 位` | 阵列提供的当前结果行有效 |
| `i_row_tile_done` | 输入 | `1 位` | 当前输入结果行为矩阵块结束行 |
| `i_row_data` | 输入 | `signed [31:0] [p_lanes]（非打包数组）` | 阵列提供的完整 32 位累加结果行 |
| `o_row_valid` | 输出 | `1 位` | 缓存向量化通路提供有效结果行 |
| `o_row_tile_done` | 输出 | `1 位` | 当前输出结果行为矩阵块结束行 |
| `o_row_data` | 输出 | `signed [31:0] [p_lanes]（非打包数组）` | 缓存送入量化通路的完整结果行 |
| `i_row_ready` | 输入 | `1 位` | 量化通路可接收当前缓存结果行 |
| `i_output_valid` | 输入 | `1 位` | 一行结果已完成后续输出，可释放对应预留 |

### `requant_group_difference` 端口

| 端口 | 方向 | 位宽或范围 | 含义 |
|---|---|---|---|
| `i_rows` | 输入 | `[31:0]` | 需要处理的完整行数 |
| `i_inverse_start` | 输入 | `[31:0]` | 当前组起始行按位取反后的值 |
| `o_difference` | 输出 | `[31:0]` | 完整行数减去当前组起始行的差值 |
| `o_carry` | 输出 | `1 位` | 最高位输出进位 |

### `requant_group_last` 端口

| 端口 | 方向 | 位宽或范围 | 含义 |
|---|---|---|---|
| `i_row` | 输入 | `[p_tile_width-1:0]` | 当前块的行坐标 |
| `i_last_row` | 输入 | `[p_tile_width-1:0]` | 最后一个块的行坐标 |
| `i_mask` | 输入 | `[p_tile_width-1:0]` | 当前复用组对应的低位掩码 |
| `o_last_tile` | 输出 | `1 位` | 当前块为完整行范围中的最后一个块 |
| `o_last_group` | 输出 | `1 位` | 当前块位于复用组末端 |

### `requant_load_advance` 端口

| 端口 | 方向 | 位宽或范围 | 含义 |
|---|---|---|---|
| `i_offset` | 输入 | `[31:0]` | 当前组内或装载偏移 |
| `i_increment` | 输入 | `[31:0]` | 本次装载推进的元素数量 |
| `o_offset` | 输出 | `[31:0]` | 推进后的装载偏移 |

### `requant_parameter_last` 端口

| 端口 | 方向 | 位宽或范围 | 含义 |
|---|---|---|---|
| `i_index` | 输入 | `[p_index_width-1:0]` | 当前参数写入索引 |
| `i_limit` | 输入 | `[31:0]` | 完整参数装载数量上限 |
| `o_last` | 输出 | `1 位` | 本次写入完成全部参数装载 |

### `requant_round_add` 端口

| 端口 | 方向 | 位宽或范围 | 含义 |
|---|---|---|---|
| `i_a` | 输入 | `[p_width-1:0]` | 量化商的完整有符号扩展位值 |
| `i_b` | 输入 | `[p_width-1:0]` | 输出零点偏移的完整有符号扩展位值 |
| `i_increment` | 输入 | `1 位` | 当前舍入要求加入的一位增量 |
| `o_sum` | 输出 | `[p_width-1:0]` | 包含舍入增量的完整定宽加法结果 |

### `requant_shift_pipeline` 端口

| 端口 | 方向 | 位宽或范围 | 含义 |
|---|---|---|---|
| `clk` | 输入 | `1 位` | 工作时钟 |
| `i_en` | 输入 | `1 位` | 推进两级乘积右移流水 |
| `i_product` | 输入 | `signed [63:0]` | 待舍入的 64 位有符号乘积 |
| `i_amount` | 输入 | `[6:0]` | 乘积的总算术右移位数 |
| `o_quotient` | 输出 | `signed [33:0]` | 右移后保留的 34 位有符号商 |
| `o_increment` | 输出 | `1 位` | 按最近偶数舍入规则需要加一 |

### `vec_requant` 端口

| 端口 | 方向 | 位宽或范围 | 含义 |
|---|---|---|---|
| `clk` | 输入 | `1 位` | 量化计算与参数装载的工作时钟 |
| `rst_n` | 输入 | `1 位` | 低有效复位；各寄存器的同步或异步复位方式由其时序逻辑决定 |
| `init_cfg` | 输入 | `1 位` | 保存量化配置并初始化参数和计算状态 |
| `cfg_per_channel` | 输入 | `1 位` | 启用逐通道乘数和移位参数 |
| `cfg_dataflow_mode` | 输入 | `1 位` | 量化参数排列方式，一表示输入驻留 |
| `cfg_s16` | 输入 | `1 位` | 启用十六位量化输出 |
| `activation_min_in` | 输入 | `signed [31:0]` | 量化结果的有符号激活下限 |
| `activation_max_in` | 输入 | `signed [31:0]` | 量化结果的有符号激活上限 |
| `dst_offset_in` | 输入 | `signed [31:0]` | 量化结果需要加上的有符号输出零点 |
| `multiplier_in` | 输入 | `signed [31:0]` | 整张量量化乘数或逐通道乘数表首地址 |
| `shift_in` | 输入 | `signed [31:0]` | 整张量量化移位量或逐通道移位表首地址 |
| `k` | 输入 | `[31:0]` | 量化输入对应的输出矩阵行数 |
| `m` | 输入 | `[31:0]` | 量化输入对应的输出矩阵列数 |
| `ia_reuse_num_in` | 输入 | `[31:0]` | 输出行分块按输入复用组推进的次数 |
| `load_quant_req` | 输出 | `1 位` | 请求取得逐通道量化参数的装载资源 |
| `load_quant_granted` | 输入 | `1 位` | 当前量化参数装载请求取得资源授予 |
| `quant_params_valid` | 输出 | `1 位` | 当前计算所需量化参数已经准备完成 |
| `dma_start` | 输出 | `1 位` | 启动当前量化参数 DMA 读取 |
| `dma_is_write` | 输出 | `1 位` | DMA 方向标志，本模块固定为读取 |
| `dma_linear_read_mode` | 输出 | `1 位` | DMA 线性读取标志，本模块使用逐行读取 |
| `dma_base_addr` | 输出 | `[REG_WIDTH-1:0]` | 当前乘数表或移位表的读取字节地址 |
| `dma_row_stride` | 输出 | `[REG_WIDTH-1:0]` | 量化参数 DMA 相邻行起点的字节跨度 |
| `dma_rows_to_read` | 输出 | `[REG_WIDTH-1:0]` | 当前量化参数 DMA 需要读取的行数 |
| `dma_burst_len_m1` | 输出 | `[7:0]` | 当前量化参数 DMA 的传输拍数减一 |
| `dma_slot_id` | 输出 | `1 位` | 量化参数 DMA 的目标槽号，恒为 0 |
| `dma_use_16bits` | 输出 | `1 位` | 量化参数 DMA 的十六位元素方式标志，恒为 0 |
| `dma_lhs_zp` | 输出 | `signed [REG_WIDTH-1:0]` | 量化参数 DMA 的零点输入，固定为零 |
| `dma_raw_data` | 输入 | `[BUS_WIDTH-1:0]` | DMA 返回的原始量化参数数据拍 |
| `dma_raw_valid` | 输入 | `1 位` | DMA 返回的量化参数数据拍有效 |
| `i_group_start` | 输入 | `1 位` | 请求预留下一组输入的量化处理容量 |
| `i_group_rows` | 输入 | `[31:0]` | 当前请求预留的输入行数 |
| `o_group_ready` | 输出 | `1 位` | 量化器可接受下一组输入 |
| `i_dw_enable` | 输入 | `1 位` | 选择共享量化器处理深度卷积请求 |
| `i_dw_valid` | 输入 | `1 位` | 深度卷积量化请求有效 |
| `o_dw_ready` | 输出 | `1 位` | 共享量化器可接收深度卷积请求 |
| `i_dw_tag` | 输入 | `1 位` | 随深度卷积结果传播的请求标签 |
| `i_dw_accumulator` | 输入 | `signed [31:0] [VLEN]（非打包数组）` | 深度卷积各通道的有符号累加结果 |
| `i_dw_multiplier` | 输入 | `signed [31:0] [VLEN]（非打包数组）` | 深度卷积各通道的有符号量化乘数 |
| `i_dw_right` | 输入 | `[5:0] [VLEN]（非打包数组）` | 深度卷积各通道乘积的右移位数 |
| `i_dw_mask` | 输入 | `[VLEN-1:0]` | 深度卷积请求的有效通道掩码 |
| `i_dw_offset` | 输入 | `signed [31:0]` | 深度卷积量化结果需要加上的输出零点 |
| `i_dw_minimum` | 输入 | `signed [31:0]` | 深度卷积量化结果的有符号下限 |
| `i_dw_maximum` | 输入 | `signed [31:0]` | 深度卷积量化结果的有符号上限 |
| `o_dw_valid` | 输出 | `1 位` | 深度卷积量化结果有效 |
| `o_dw_tag` | 输出 | `1 位` | 当前深度卷积结果对应的请求标签 |
| `in_valid` | 输入 | `1 位` | 常规输入累加结果向量有效 |
| `in_tile_done` | 输入 | `1 位` | 当前常规输入为分块最后一行 |
| `in_vec_s32` | 输入 | `signed [31:0] [VLEN]（非打包数组）` | 常规输入的三十二位有符号累加结果向量 |
| `out_valid` | 输出 | `1 位` | 常规量化输出向量有效 |
| `out_tile_done` | 输出 | `1 位` | 当前常规输出为分块最后一行 |
| `out_vec_s8` | 输出 | `signed [ 7:0] [VLEN]（非打包数组）` | 完成激活限幅的八位有符号量化向量 |
| `out_vec_s16` | 输出 | `signed [15:0] [VLEN]（非打包数组）` | 完成激活限幅的十六位有符号量化向量 |
| `quant_multiplier_lane` | 输出 | `signed [31:0] [VLEN]（非打包数组）` | 当前各通道使用的原始量化乘数观察值 |
| `quant_shift_lane` | 输出 | `signed [31:0] [VLEN]（非打包数组）` | 当前各通道使用的原始量化移位参数观察值 |
<!-- writeback-ports-end -->
