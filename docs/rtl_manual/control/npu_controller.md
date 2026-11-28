# `npu_controller`

![控制器组成](../figures/control/controller.png)

可编辑图源：[controller.drawio](../figures/control/controller.drawio)。图中的 `u_issue_requests` 为实际实例；其余方框表示模块边界及内部逻辑。`p_external_ia_issue=1` 时，`send_ia_trigger` 选择外部 `i_ia_issue_qualified`，否则选择 `u_issue_requests.o_trigger`。

### 功能与完整接口

控制器检查矩阵参数，初始化加载器和写回模块，管理驻留操作数预取及提交，协调输入组发送，并报告任务完成。`WEIGHT_WIDTH`、`DATA_WIDTH`、`SIZE`、`BUS_WIDTH`、`REG_WIDTH` 和 `p_external_ia_issue` 是实例参数。

地址、维度、步长和量化参数均为 `REG_WIDTH` 位，量化参数有符号；`err_code` 为 2 位，其他列出的控制信号均为 1 位。

| 信号 | 方向 | 位宽 | 含义 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟，上升沿更新状态。 |
| `rst_n` | 输入 | 1 | 低有效异步复位。 |
| `calc_start` | 输入 | 1 | 在空闲状态请求启动任务并检查配置。 |
| `cfg_16bits_ia` | 输入 | 1 | 在启动边沿采样的 16 位输入激活格式选择。 |
| `cfg_tiling_error` | 输入 | 1 | 派生矩阵分块配置无效。 |
| `cfg_dataflow_mode` | 输入 | 1 | 数据流模式输入：0 为权重驻留，1 为输入驻留；当前控制逻辑未使用。 |
| `sa_ready` | 输出 | 1 | 控制器处于 `IDLE` 时为高。 |
| `lhs_base` | 输入 | `REG_WIDTH` | 左操作数首字节地址，用于检查必需资源。 |
| `rhs_base` | 输入 | `REG_WIDTH` | 右操作数首字节地址，用于检查必需资源。 |
| `dst_base` | 输入 | `REG_WIDTH` | 输出矩阵首字节地址，用于检查必需资源。 |
| `bias_base` | 输入 | `REG_WIDTH` | 偏置首字节地址；零表示不等待偏置。 |
| `q_mult_pt` | 输入 | `REG_WIDTH`，有符号 | 整张量乘数或逐通道乘数表首地址，参与配置检查。 |
| `q_shift_pt` | 输入 | `REG_WIDTH`，有符号 | 整张量移位参数或逐通道移位表首地址，参与配置检查。 |
| `use_per_channel` | 输入 | 1 | 置位时按逐通道参数地址检查配置。 |
| `k` | 输入 | `REG_WIDTH` | 输出矩阵行数，零值使配置无效。 |
| `n` | 输入 | `REG_WIDTH` | 归约长度，零值使配置无效。 |
| `m` | 输入 | `REG_WIDTH` | 输出矩阵列数，零值使配置无效。 |
| `lhs_row_stride_b` | 输入 | `REG_WIDTH` | 左操作数相邻行的字节步长。 |
| `dst_row_stride_b` | 输入 | `REG_WIDTH` | 输出矩阵相邻行的字节步长。 |
| `rhs_col_stride_b` | 输入 | `REG_WIDTH` | 右操作数相邻存储行的字节步长。 |
| `init_cfg_ia` | 输出 | 1 | `INIT` 状态边沿产生的输入加载器初始化脉冲。 |
| `init_cfg_weight` | 输出 | 1 | `INIT` 状态边沿产生的权重加载器初始化脉冲。 |
| `init_cfg_bias` | 输出 | 1 | `INIT` 状态边沿产生的偏置加载器初始化脉冲。 |
| `init_cfg_requant` | 输出 | 1 | `INIT` 状态边沿产生的量化模块初始化脉冲。 |
| `init_cfg_oa` | 输出 | 1 | `INIT` 状态边沿产生的输出写回模块初始化脉冲。 |
| `use_16bits` | 输出 | 1 | `INIT` 边沿更新的已保存输入精度。 |
| `partial_sum_calc_over` | 输入 | 1 | 待处理计算尾部完成，用于更新尾部计数。 |
| `partial_sum_advance_ready` | 输入 | 1 | 部分和通路允许推进下一输入组。 |
| `tile_calc_over` | 输入 | 1 | 部分和最终分块输出完成标志；当前控制逻辑未使用。 |
| `send_ia_trigger` | 输出 | 1 | 本周期输入组发送触发；来源由 `p_external_ia_issue` 选择。 |
| `o_ia_issue_eligible` | 输出 | 1 | 部分和、输入、辅助条件、控制状态及输出空间已满足。 |
| `o_ia_issue_prepared` | 输出 | 1 | 部分和、输入、辅助条件及控制状态已满足，尚未检查输出空间。 |
| `i_ia_issue_qualified` | 输入 | 1 | 外部形成的完整发送资格，在外部选择模式下直接驱动触发。 |
| `ia_sending_done` | 输入 | 1 | 当前输入组发送完成，`IA_WAIT` 据此返回权重处理。 |
| `ia_data_valid` | 输入 | 1 | 待发送的输入激活数据已就绪。 |
| `ps_frame_ready` | 输入 | 1 | 部分和存储已准备接收当前帧。 |
| `weight_commit` | 输出 | 1 | 寄存输出，提交已准备的驻留操作数块。 |
| `send_weight_trigger` | 输出 | 1 | 寄存输出，启动驻留操作数块预取发送。 |
| `weight_sending_done` | 输入 | 1 | 驻留操作数块发送完成。 |
| `weight_data_valid` | 输入 | 1 | 可供发送的驻留操作数块有效。 |
| `weight_resident` | 输入 | 1 | 所需操作数块已驻留于阵列。 |
| `bias_valid` | 输入 | 1 | 当前计算组所需偏置有效。 |
| `bias_sleep` | 输入 | 1 | 当前计算组复用部分和，无需等待偏置。 |
| `quant_params_valid` | 输入 | 1 | 当前计算组所需量化参数有效。 |
| `fifo_full_flag` | 输入 | 1 | 输出缓冲容量不足时阻止输入发送。 |
| `oa_calc_over` | 输入 | 1 | 输出写回完成，参与结束当前任务和抑制发送。 |
| `done_valid` | 输出 | 1 | 寄存的任务完成状态有效信号。 |
| `done_ready` | 输入 | 1 | 上层准备接收完成状态。 |
| `err_code` | 输出 | 2 | 寄存的完成状态码：00 正常、01 配置错误、10 必需资源缺失。 |

### 行为与时序

1. `sa_ready` 在 `IDLE` 为高。`IDLE && calc_start` 边沿保存输入精度并检查配置。必需的三个基址、三个维度及三个步长均须非零；分块错误也使配置无效。实际 `check_config_valid` 在逐通道模式下仅当 `q_mult_pt` 与 `q_shift_pt` **同时为零**时将量化参数判为无效；`get_error_type` 在任一为零时归类为配置错误。
2. 配置有效时进入 `INIT`，该状态边沿使五个 `init_cfg_*` 寄存输出置位，随后默认清零。`use_16bits` 在同一边沿更新。控制器通过 `send_weight_trigger` 预取不在阵列驻留的块；发送完成后保存 `shadow_ready`，在 `WEIGHT_START` 提交。已有驻留块允许一次复用。
3. 输入发送资格组合考虑 `ps_frame_ready`、输入数据、计算尾部、量化参数、偏置、输出空间及任务完成状态。`compute_tail_count` 在发送组而未同时完成尾部时加一，在尾部完成而未同时发送时减一；同时发生时保持。`partial_sum_advance_ready` 可允许尾部尚未全部结束时推进。
4. `IA_WAIT` 等待 `ia_sending_done` 后返回驻留块处理。`oa_calc_over` 触发完成路径；`done_valid` 为寄存输出，由 `oa_calc_over`、`WAIT_DONE` 或 `ERROR` 的当前值形成。`WAIT_DONE` 和 `ERROR` 等待 `done_ready`。错误码在 `ERROR` 状态边沿更新，必需地址缺失优先报告 `2'b10`，其他已识别配置错误为 `2'b01`。

### 启动时序示例

![控制器启动时序](../figures/control/timing/controller-start.png)

[可编辑时序源](../figures/control/timing/controller-start.json5) · [SVG](../figures/control/timing/controller-start.svg) · [离线交互页面](../figures/control/timing/controller-start.html)

示例中复位已释放，配置有效，并且权重条件尚未使状态离开 `WEIGHT_START`。`calc_start` 在时钟上升沿 2 被采样，状态进入 `INIT`；上升沿 3 更新初始化输出并进入 `WEIGHT_START`，上升沿 4 清除初始化输出。图中输入变化表示在采样边沿之前已经稳定，间隔为示例而非固定任务延迟。
