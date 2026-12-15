# `npu_controller` 与 `ps_window_scheduler`

控制子系统由矩阵执行主控制器 [`npu_controller.sv`](../../../rtl/npu/control/npu_controller.sv) 与部分和窗口调度器 [`ps_window_scheduler.sv`](../../../rtl/npu/control/ps_window_scheduler.sv) 共同组成。前者负责矩阵参数校验、加载器与写回模块初始化、驻留操作数预取提交以及输入激活（IA）组发射控制；后者负责按部分和（PS）存储容量与归约深度拆分并推进多帧窗口命令。

![主控制器七态状态机与部分和窗口调度十阶段流程](../figures/control/controller-state-flow.png)

可编辑图源：[controller-state-flow.drawio](../figures/control/controller-state-flow.drawio)。左半部分展示 `npu_controller` 移除不可达 `WEIGHT_WAIT` 后的七态状态机与末级 `ps_frame_ready` 门控结构，右半部分展示 `ps_window_scheduler` 的十阶段窗口调度流程与背压排空恢复机制。

## 主控制器状态机与时序优化（`npu_controller`）

`npu_controller` 采用 3 位编码的七态有限状态机：`IDLE (0)`、`INIT (1)`、`WEIGHT_START (2)`、`IA_START (3)`、`IA_WAIT (4)`、`WAIT_DONE (5)` 与 `ERROR (6)`，移除了旧版本中不可达的 `WEIGHT_WAIT` 状态及冗余外部发射切换逻辑，并统一采用内部组合条件生成 `send_ia_trigger`。

![控制器完成状态处理](../figures/control/controller-completion-flow.png)

可编辑图源：[controller-completion-flow.drawio](../figures/control/controller-completion-flow.drawio)。`done_valid` 为寄存输出，其更新依据包括 `oa_calc_over`、`WAIT_DONE` 与 `ERROR`。

### 状态推进与关键路径收敛机制

1. **配置校验与错误码一致化**：`sa_ready` 在 `IDLE` 为高。当 `IDLE && calc_start` 成立时，控制器校验三个操作数基址（`lhs_base`、`rhs_base`、`dst_base`）、三个矩阵维度（`k`、`n`、`m`）、三个行步长（`lhs_row_stride_b`、`dst_row_stride_b`、`rhs_col_stride_b`）以及 `cfg_tiling_error`。在逐通道量化模式下（`use_per_channel = 1`），`check_config_valid` 与 `get_error_type` 均按 `(q_mult_pt == '0) && (q_shift_pt == '0)` 一致判定配置错误；必需地址缺失优先报告 `err_code = 2'b10`，其余配置错误报告 `2'b01`，并进入 `ERROR` 置位 `done_valid` 等待 `done_ready`。
2. **高扇出初始化脉冲控制**：配置合法后进入 `INIT`，模块在时钟边沿同时置位 5 路单拍寄存脉冲 `init_cfg_ia`、`init_cfg_weight`、`init_cfg_bias`、`init_cfg_requant` 与 `init_cfg_oa`，下一拍自动清零。对应的 5 个寄存输出 `init_cfg_*_q` 均附加 `(* equivalent_register_removal = "no", max_fanout = 64 *)` 综合属性，抑制跨子模块扇出膨胀。
3. **驻留操作数预取与提交**：进入 `WEIGHT_START` 后，控制器通过 `send_weight_trigger` 预取尚未驻留的操作数块；待 `weight_sending_done` 完成后置位 `shadow_ready`，并输出寄存信号 `weight_commit` 提交至脉动阵列。若 `weight_resident` 为高，模块允许直接复用既有驻留块。
4. **末级 `ps_frame_ready` 门控**：在输入激活组发射判断中，模块以单比特输入 `i_bias_present` 替代原有的 32 位 `bias_base == 0` 判零逻辑，并将晚到达的部分和帧就绪信号 `ps_frame_ready` 推至组合逻辑最后一级：`issue_core_ready = issue_data_ready && issue_aux_ready`，`issue_pre_ready = issue_state_available && issue_core_ready`，最终由 `issue_ia_now = ps_frame_ready && issue_core_ready` 驱动状态跳转、由 `send_ia_trigger = ps_frame_ready && issue_pre_ready` 驱动发射触发，缩短关键路径组合深度。
5. **尾部计数与完成握手**：`IA_WAIT` 等待 `ia_sending_done` 后返回 `WEIGHT_START`；`compute_tail_count` 跟踪已发射但尚未收到 `partial_sum_calc_over` 的在途计算尾部。当 `oa_calc_over` 有效时控制器转入 `WAIT_DONE` 并置位 `done_valid`，收到 `done_ready` 后返回 `IDLE`。

### 启动时序示例

![控制器启动时序](../figures/control/timing/controller-start.png)

[可编辑时序源](../figures/control/timing/controller-start.json5) · [SVG](../figures/control/timing/controller-start.svg) · [离线交互页面](../figures/control/timing/controller-start.html)

示例中复位已释放、配置合法且权重条件尚未使状态离开 `WEIGHT_START`。`calc_start` 在时钟上升沿 2 被采样，状态进入 `INIT`；上升沿 3 更新 5 路初始化脉冲并进入 `WEIGHT_START`，上升沿 4 清除初始化脉冲。

### `npu_controller` 参数与接口

实例参数默认值：`WEIGHT_WIDTH = 16`、`DATA_WIDTH = 16`、`SIZE = 16`、`BUS_WIDTH = 32`、`REG_WIDTH = 32`。

| 信号 | 方向 | 位宽 | 含义 |
| --- | --- | --- | --- |
| `clk` | 输入 | 1 | 工作时钟，上升沿更新状态。 |
| `rst_n` | 输入 | 1 | 低有效异步复位。 |
| `calc_start` | 输入 | 1 | 在空闲状态请求启动任务并检查配置。 |
| `cfg_tiling_error` | 输入 | 1 | 派生矩阵分块配置无效。 |
| `sa_ready` | 输出 | 1 | 控制器处于 `IDLE` 时为高。 |
| `lhs_base` | 输入 | `REG_WIDTH` | 左操作数首字节地址，用于检查必需资源。 |
| `rhs_base` | 输入 | `REG_WIDTH` | 右操作数首字节地址，用于检查必需资源。 |
| `dst_base` | 输入 | `REG_WIDTH` | 输出矩阵首字节地址，用于检查必需资源。 |
| `i_bias_present` | 输入 | 1 | 当前执行步骤需要等待偏置数据有效。 |
| `q_mult_pt` | 输入 | `REG_WIDTH`，有符号 | 逐张量量化乘数或逐通道乘数表首地址。 |
| `q_shift_pt` | 输入 | `REG_WIDTH`，有符号 | 逐张量量化移位量或逐通道移位表首地址。 |
| `use_per_channel` | 输入 | 1 | 置位时按逐通道量化参数模式检查配置。 |
| `k` | 输入 | `REG_WIDTH` | 输出矩阵行数，零值使配置无效。 |
| `n` | 输入 | `REG_WIDTH` | 矩阵乘法的归约长度，零值使配置无效。 |
| `m` | 输入 | `REG_WIDTH` | 输出矩阵列数，零值使配置无效。 |
| `lhs_row_stride_b` | 输入 | `REG_WIDTH` | 左操作数相邻行的字节步长。 |
| `dst_row_stride_b` | 输入 | `REG_WIDTH` | 输出矩阵相邻行的字节步长。 |
| `rhs_col_stride_b` | 输入 | `REG_WIDTH` | 右操作数相邻存储行的字节步长。 |
| `init_cfg_ia` | 输出 | 1 | `INIT` 状态边沿产生的输入加载器初始化单拍脉冲。 |
| `init_cfg_weight` | 输出 | 1 | `INIT` 状态边沿产生的权重加载器初始化单拍脉冲。 |
| `init_cfg_bias` | 输出 | 1 | `INIT` 状态边沿产生的偏置加载器初始化单拍脉冲。 |
| `init_cfg_requant` | 输出 | 1 | `INIT` 状态边沿产生的量化模块初始化单拍脉冲。 |
| `init_cfg_oa` | 输出 | 1 | `INIT` 状态边沿产生的输出写回模块初始化单拍脉冲。 |
| `partial_sum_calc_over` | 输入 | 1 | 待处理计算尾部完成，用于递减尾部计数。 |
| `send_ia_trigger` | 输出 | 1 | 本周期输入组发送触发（末级经 `ps_frame_ready` 门控）。 |
| `ia_sending_done` | 输入 | 1 | 当前输入组发送完成，`IA_WAIT` 据此返回 `WEIGHT_START`。 |
| `ia_data_valid` | 输入 | 1 | 待发送的输入激活数据已就绪。 |
| `ps_frame_ready` | 输入 | 1 | 部分和存储已准备接收当前帧；默认 `1'b1`。 |
| `weight_commit` | 输出 | 1 | 寄存输出，提交已准备的驻留操作数块。 |
| `send_weight_trigger` | 输出 | 1 | 寄存输出，启动驻留操作数块预取发送。 |
| `weight_sending_done` | 输入 | 1 | 驻留操作数块发送完成。 |
| `weight_data_valid` | 输入 | 1 | 可供发送的驻留操作数块有效。 |
| `weight_resident` | 输入 | 1 | 所需操作数块已驻留于阵列；默认 `1'b0`。 |
| `bias_valid` | 输入 | 1 | 当前计算组所需偏置有效。 |
| `bias_sleep` | 输入 | 1 | 当前计算组通过部分和回灌，无需等待偏置。 |
| `quant_params_valid` | 输入 | 1 | 当前计算组所需量化参数有效。 |
| `fifo_full_flag` | 输入 | 1 | 输出缓冲容量不足时阻止输入发送。 |
| `oa_calc_over` | 输入 | 1 | 输出写回完成，触发进入 `WAIT_DONE` 并抑制新发送。 |
| `done_valid` | 输出 | 1 | 寄存的任务完成状态有效信号。 |
| `done_ready` | 输入 | 1 | 上层准备接收完成状态。 |
| `err_code` | 输出 | 2 | 寄存的完成状态码：`00` 正常、`01` 配置错误、`10` 必需资源缺失。 |

## 部分和窗口调度器更新（`ps_window_scheduler`）

源码：[`ps_window_scheduler.sv`](../../../rtl/npu/control/ps_window_scheduler.sv)。模块按部分和物理帧槽总数 `FRAME_COUNT`（默认 16）与窗口上限 `window_frames` 管理部分和生命周期，将大矩阵归约任务拆解为带槽号与预留行数的帧命令序列，并提前提供下一帧预读参数（`lookahead_*`）。

### 十阶段状态机与背压恢复机制

模块采用十阶段状态机（`phase_t`）：

1. **空闲与五拍准备流水（`IDLE` → `PREPARING` → `PREPARE_PARTS` → `PREPARE_CAPS` → `PREPARE_PRODUCTS` → `PREPARE_TARGET`）**：采样 `stream_rows`、`stationary_rows`、`reduction`、`reuse_rows`、`window_frames` 与 `slice_tiles`，逐拍完成分块数拆分、复用上限裁剪、乘积计算与目标窗口边界确定；若 `config_error` 非零则直接上报错误结束。
2. **开帧与归约清扫（`OPENING` ↔ `SWEEPING`）**：`OPENING` 阶段分配空闲部分和帧槽并置位 `frame_init = 1`，将流式起始行 `p0`、归约起点 `q0`、驻留起始位置 `column0`、有效行列数 `rows`/`cols` 与预留行数 `reserve_rows` 输出至执行通路；当活跃帧数达到窗口上限或流式行全部打开后转入 `SWEEPING`，沿归约维逐次推进窗内活跃帧，最后一段归约置位 `frame_final = 1` 并释放槽位。
3. **背压保护排空与完成（`DRAINING` → `COMPLETE`）**：若在 `OPENING` 期间收到部分和存储背压信号 `command_pressure`，调度器提前转入 `SWEEPING` 以腾出槽位；若在 `SWEEPING` 期间收到 `command_pressure`，调度器锁定受保护帧编号 `resume_id` 并进入 `DRAINING`，优先完成受保护帧的剩余归约并释放存储空间，解除背压后恢复正常调度。全部帧归约完毕后进入 `COMPLETE`，置位 `done_valid` 等待 `done_ready`。

### 时序收敛与结构优化

针对多帧槽调度器的关键组合路径，模块实施了六项结构收敛优化，将寄存器到寄存器最大逻辑级数从 20 级降至 11 级：

- **并行行比较与减一**：预先并行计算 `cfg_rows_lt_stream`、`cfg_rows_minus1` 与 `stream_rem_minus1`，消除串行比较后减法链路。
- **单路径位宽匹配算术**：移除原有多状态影子计算树，统一使用位宽匹配的单路径算术表达式。
- **4 位分组两级并行优先编码器**：通过 `ps_scheduler_priority` 将 16 槽位活跃帧选择拆分为 4 组 4 位局部优先编码加组间二级选择，降低优先编码级联深度。
- **共享 32 位行加法器与整字右移写回**：通过 `shared_row_sum` 复用单一 32 位行加法器更新帧进度，并将 `frame_k[active_id]` 改为整字右移写回（`TILE_W'(active_q_next >> SHIFT)`），消除第 3 个异步读端口并消除 Vivado `[Synth 8-7032]` 综合告警。
- **四级预读流水**：通过 `prediction_valid[3:0]` 维护 4 级 `lookahead_*` 预测流水，提前输出下一帧的 `lookahead_q0`、`lookahead_column`、`lookahead_cols` 与 `lookahead_count_k`，隐藏权重预取延迟。

### `ps_window_scheduler` 参数与接口

实例参数默认值：`SIZE = 16`、`FRAME_COUNT = 16`、`MAX_REUSE_TILES = 0`（0 表示无复用块数硬上限）。

| 信号 | 方向 | 位宽 | 含义 |
| --- | --- | --- | --- |
| `clk` / `rst_n` | 输入 | 1 / 1 | 工作时钟与低有效异步复位。 |
| `start` | 输入 | 1 | 接收当前矩阵任务并启动十阶段帧调度。 |
| `stream_rows` / `stationary_rows` | 输入 | 32 / 32 | 流式操作数方向总行数与驻留操作数方向总行数。 |
| `reduction` | 输入 | 32 | 矩阵任务的完整归约长度。 |
| `reuse_rows` | 输入 | 32 | 每个帧沿流式方向保留的矩阵块数。 |
| `window_frames` | 输入 | 32 | 窗口内允许同时保留的部分和帧数上限。 |
| `slice_tiles` | 输入 | 32 | 单条帧命令沿流式行方向处理的矩阵块数。 |
| `config_error` | 输入 | 2 | 上层任务配置检查产生的错误码。 |
| `ready` | 输出 | 1 | 调度器空闲并可接收新任务。 |
| `done_valid` / `done_ready` | 输出 / 输入 | 1 / 1 | 任务完成状态握手信号。 |
| `err_code` | 输出 | 2 | 任务正常完成或配置/背压错误状态码。 |
| `command_valid` / `command_ready` | 输出 / 输入 | 1 / 1 | 帧命令有效与执行通路就绪握手信号。 |
| `command_pressure` | 输入 | 1 | 部分和存储背压信号，触发提前清扫或进入 `DRAINING`。 |
| `command_complete` | 输入 | 1 | 当前帧命令已完成数据处理。 |
| `frame_id` | 输出 | `$clog2(FRAME_COUNT)` | 当前帧命令使用的物理部分和槽号。 |
| `p0` / `q0` / `column0` | 输出 | 32 / 32 / 32 | 当前帧的流式起始行、归约起点与驻留起始位置。 |
| `rows` / `cols` / `count_k` | 输出 | 32 / 32 / 32 | 当前帧命令的有效流式行数、驻留行数与归约元素数。 |
| `reserve_rows` | 输出 | 32 | 当前帧命令需要预留的部分和行数。 |
| `frame_init` / `frame_final` | 输出 | 1 / 1 | 当前命令是否开始首次归约或完成最终归约。 |
| `command_active` | 输出 | 1 | 当前帧命令已接收且尚未完成。 |
| `lookahead_valid` | 输出 | 1 | 下一帧预读参数有效标志。 |
| `lookahead_q0` / `lookahead_column` | 输出 | 32 / 32 | 下一帧预读的归约起点与驻留起始位置。 |
| `lookahead_cols` / `lookahead_count_k` | 输出 | 32 / 32 | 下一帧预读的驻留有效行数与归约元素数。 |
