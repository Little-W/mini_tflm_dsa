# `compute_core`

该模块将偏置或重放的部分和作为阵列初值，执行权重驻留乘加，再通过 `ps_buffer` 管理中间部分和与最终结果。默认 `SIZE=16`、激活和权重宽度均为 16 位，阵列累加宽度固定为 32 位。存储池、帧数量、重用次数及外部存储接口宽度由模块参数确定。

![计算核心结构](../figures/compute/compute-core.png)

图源：[compute-core.drawio](../figures/compute/compute-core.drawio) · [SVG](../figures/compute/compute-core.svg)。

阵列内部的单元连接、权重装载与提交见 [ws_systolic_array](ws_systolic_array.md)，单个计算单元的寄存与乘加路径见 [ws_systolic_cell](ws_systolic_cell.md)。

参数默认值：`SIZE=16`，`DATA_WIDTH=16`，`WEIGHT_WIDTH=16`，`PS_FRAME_COUNT=SIZE`，`MAX_IA_REUSE=2`，`PS_STORAGE_ROWS=0`，`PS_EXTERNAL_RAM=0`，`p_fixed_ps_channels=0`，`PS_POOL_BYTES=GEMMORA_PS_POOL_BYTES`（未预定义时为 12288），`PS_BANK_BYTES=2048`，`PS_DIRECTORY_ROWS=PS_FRAME_COUNT*MAX_IA_REUSE*SIZE`。`PS_RAM_ADDR_BITS` 在外部存储时为 `$clog2(PS_POOL_BYTES/16)`，否则为 `$clog2(PS_POOL_BYTES/64)` 与 1 的较大值。

下表数组维度写在元素位宽之后；有符号数标为 signed。

| 端口 | 方向 | 位宽及数组 | 功能 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 低有效复位。 |
| `ps_store_cfg_valid` | 输入 | 1 | 部分和存储配置有效。 |
| `ps_pool_bank_words` | 输入 | 32 | 每个存储块可用字数。 |
| `ps_pool_bank_count` | 输入 | 32 | 可用存储块数。 |
| `ps_directory_stride` | 输入 | 32 | 相邻帧的行目录间隔。 |
| `ps_ram_read_en` | 输出 | 4 | 四路存储读取使能。 |
| `ps_ram_read_addr` | 输出 | `PS_RAM_ADDR_BITS` × 4 | 四路读取地址。 |
| `ps_ram_read_data` | 输入 | 128 × 4 | 四路读取返回数据。 |
| `ps_ram_write_en` | 输出 | 4 | 四路存储写入使能。 |
| `ps_ram_write_addr` | 输出 | `PS_RAM_ADDR_BITS` × 4 | 四路写入地址。 |
| `ps_ram_write_data` | 输出 | 128 × 4 | 四路写入数据。 |
| `weight_commit` | 输入 | 1 | 提交预取权重。 |
| `store_weight_req` | 输入 | 1 | 使能权重装载。 |
| `weight_in` | 输入 | signed `WEIGHT_WIDTH` × `SIZE` | 逐列权重。 |
| `ia_vec_in` | 输入 | signed `DATA_WIDTH` × `SIZE` | 输入激活向量。 |
| `ia_row_valid` | 输入 | 1 | 输入行有效。 |
| `final_output_overlap` | 输入 | 1 | 允许最终输出与后续处理重叠。 |
| `direct_final_stream` | 输入 | 1 | 选择最终结果直接输出模式。 |
| `active_columns` | 输入 | `$clog2(SIZE)+1` | 有效输出列数；当前模块未使用。 |
| `ia_tile_start` | 输入 | 1 | 为当前输入分块提供部分和回放触发信号，连接 `ps_buffer.send_ia_trigger`。 |
| `ia_calc_done` | 输入 | 1 | 标记当前输入行属于最终累加分块。 |
| `ia_is_init_data` | 输入 | 1 | 当前行开始新一轮部分和累加。 |
| `ia_l1_switch` | 输入 | 1 | 一级分组切换标志；当前模块未使用。 |
| `ia_sending_done` | 输入 | 1 | 标记当前输入行为一组输入的末行。 |
| `send_ia_trigger` | 输入 | 1 | 接受部分和帧描述符，连接 `ps_buffer.frame_accept`。 |
| `ps_frame_request` | 输入 | 1 | 请求部分和帧。 |
| `ps_frame_id` | 输入 | `PS_FRAME_COUNT>1 ? $clog2(PS_FRAME_COUNT) : 1` | 帧编号。 |
| `ps_frame_rows` | 输入 | 32 | 帧有效行数。 |
| `ps_frame_reserve_rows` | 输入 | 32 | 预留行数。 |
| `ps_frame_word_cap` | 输入 | 3 | 每行允许的数据字上限。 |
| `ps_frame_init` | 输入 | 1 | 首次累加标志。 |
| `ps_frame_final` | 输入 | 1 | 最终累加标志。 |
| `ps_force_raw` | 输入 | 1 | 请求原始格式。 |
| `ps_frame_ready` | 输出 | 1 | 帧接收许可。 |
| `ps_frame_pressure` | 输出 | 1 | 帧容量压力。 |
| `ps_frame_complete` | 输出 | 1 | 帧处理完成。 |
| `bias_sleep` | 输入 | 1 | 选择已缓存的部分和作为初值。 |
| `bias_in` | 输入 | signed 32 × `SIZE` | 逐通道偏置。 |
| `acc_data_out` | 输出 | signed 32 × `SIZE` | 逐通道累加结果。 |
| `acc_data_valid` | 输出 | 1 | 结果有效。 |
| `partial_sum_calc_over` | 输出 | 1 | 部分和计算阶段完成。 |
| `partial_sum_advance_ready` | 输出 | 1 | 允许推进下一分块。 |
| `tile_calc_over` | 输出 | 1 | 矩阵分块完成。 |
| `ps_capacity_fault` | 输出 | 1 | 部分和存储容量或访问故障。 |

带默认值的输入端口包括：`ps_store_cfg_valid=0`；`ps_pool_bank_words` 在外部 RAM 模式为 `PS_BANK_BYTES/16`、否则为 `PS_POOL_BYTES/64`；`ps_pool_bank_count` 在外部 RAM 模式为 `PS_POOL_BYTES/PS_BANK_BYTES`、否则为 4；`ps_directory_stride=MAX_IA_REUSE*SIZE`；`ps_ram_read_data` 的各元素为 0；`final_output_overlap=0`、`direct_final_stream=0`、`active_columns=SIZE`；`ps_frame_request=0`、`ps_frame_id=0`、`ps_frame_rows=0`、`ps_frame_reserve_rows=0`、`ps_frame_word_cap=4`、`ps_frame_init=0`、`ps_frame_final=0`、`ps_force_raw=0`。

`ia_row_valid` 及其限定的 `ia_calc_done`、`ia_is_init_data`、`ia_sending_done` 经过 `SIZE` 级寄存后进入 `ps_buffer`，使标志随阵列数据传播。`ia_sending_done` 应与 `ia_row_valid` 同时有效。阵列始终计算，行有效标志用于限定后续处理。`ps_acc_out` 和 `ps_acc_data_valid` 在输出边界再寄存一级，`tile_calc_over` 也寄存一级。`partial_sum_advance_ready` 直接等于 `direct_final_stream`。

`partial_sum_calc_over` 对中间组在延迟后的组末标志出现时有效；最终组通过 `final_output_complete` 产生，其时序受 `final_output_overlap` 控制。帧接收许可及帧完成的具体条件由 `ps_buffer` 实现，参见 [buffers.md](../buffers.md)。

## 最终行时序示例

示例采用 `SIZE=2`，寄存器在时钟上升沿同步采样。

![计算核心最终行时序](../figures/compute/timing/core-final-row.png)

时序文件：[JSON5](../figures/compute/timing/core-final-row.json5) · [SVG](../figures/compute/timing/core-final-row.svg) · [PNG](../figures/compute/timing/core-final-row.png) · [HTML](../figures/compute/timing/core-final-row.html)。

## 偏置选择子模块

以下模块由 `compute_core` 直接例化，用于在首轮累加与后续累加之间切换偏置输入。

### `bias_mux`

参数默认值：`SIZE=4`、`DATA_WIDTH=32`。

| 端口 | 方向 | 位宽及数组 | 功能 |
|---|---|---|---|
| `bias_sleep` | 输入 | 1 | 选择部分和。 |
| `bias_in` | 输入 | signed `DATA_WIDTH` × `SIZE` | 逐通道偏置。 |
| `ps_in` | 输入 | signed `DATA_WIDTH` × `SIZE` | 已存部分和。 |
| `sum_in` | 输出 | signed `DATA_WIDTH` × `SIZE` | 所选初值。 |

该组合模块对每个通道选择初值：`bias_sleep=0` 时 `sum_in[i]=bias_in[i]`，为 1 时选择 `ps_in[i]`。`SIZE` 为通道数，`DATA_WIDTH` 为每个有符号元素的宽度。模块没有时钟、寄存器或握手。
