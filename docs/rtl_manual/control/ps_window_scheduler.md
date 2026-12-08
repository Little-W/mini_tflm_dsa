# `ps_window_scheduler`

此模块按帧保存累加进度，并产生执行命令与预读参数。实例参数 `SIZE`、`FRAME_COUNT` 和 `MAX_REUSE_TILES` 分别定义块大小、物理帧槽数及复用上限。

![帧调度与命令处理](../figures/control/scheduler-command-flow.png)

可编辑图源：[scheduler-command-flow.drawio](../figures/control/scheduler-command-flow.drawio)。图示任务配置、命令接收和完成处理；预读路径及容量压力的详细恢复过程见下文。

保存候选命令要求 `candidate_ready=1`，并且 `command_active=0`、`command_buffer_valid=0`。

除 `frame_id`、`config_error`、`err_code` 以及单比特控制信号以外，各尺寸、位置和预读数值均为 32 位。两个错误码为 2 位；`frame_id` 位宽为 `FRAME_COUNT > 1 ? $clog2(FRAME_COUNT) : 1`。

| 信号 | 方向 | 位宽 | 含义 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟，上升沿更新调度状态。 |
| `rst_n` | 输入 | 1 | 低有效异步复位。 |
| `start` | 输入 | 1 | 空闲时启动任务并接收调度参数。 |
| `stream_rows` | 输入 | 32 | 流式操作数方向的总行数。 |
| `stationary_rows` | 输入 | 32 | 驻留操作数方向的总行数。 |
| `reduction` | 输入 | 32 | 任务的完整累加维度长度。 |
| `reuse_rows` | 输入 | 32 | 每帧沿流式方向保留的矩阵块数。 |
| `window_frames` | 输入 | 32 | 窗口内允许同时保留的部分和帧数。 |
| `slice_tiles` | 输入 | 32 | 每条帧命令处理的流式方向块数；零选择未切片方式。 |
| `config_error` | 输入 | 2 | 上游配置错误码；非零时用于任务完成状态。 |
| `ready` | 输出 | 1 | `IDLE` 时为高，表示可启动任务。 |
| `done_valid` | 输出 | 1 | `COMPLETE` 时为高，等待完成状态接收。 |
| `done_ready` | 输入 | 1 | 完成状态的接收就绪，允许返回空闲。 |
| `err_code` | 输出 | 2 | 本任务配置或容量检查结果。 |
| `command_valid` | 输出 | 1 | 待接收的帧命令及描述字段有效。 |
| `command_ready` | 输入 | 1 | 执行通路准备接收命令。 |
| `command_pressure` | 输入 | 1 | 部分和存储请求提前处理容量压力。 |
| `command_complete` | 输入 | 1 | 活动帧命令完成，允许更新帧进度。 |
| `frame_id` | 输出 | `ID_W` | 当前命令使用的物理部分和槽号。 |
| `p0` | 输出 | 32 | 当前帧沿流式方向的起始行位置。 |
| `q0` | 输出 | 32 | 当前命令的累加维度起点。 |
| `column0` | 输出 | 32 | 当前帧沿驻留方向的起始位置。 |
| `rows` | 输出 | 32 | 当前帧沿流式方向的有效行数。 |
| `cols` | 输出 | 32 | 当前帧沿驻留方向的有效行数。 |
| `count_k` | 输出 | 32 | 当前命令处理的累加维度元素数。 |
| `reserve_rows` | 输出 | 32 | 当前帧命令需要预留的部分和行数。 |
| `frame_init` | 输出 | 1 | 当前命令执行该帧的首次累加。 |
| `frame_final` | 输出 | 1 | 当前命令执行该帧的最终累加。 |
| `command_active` | 输出 | 1 | 帧命令已经接收且尚未完成。 |
| `lookahead_valid` | 输出 | 1 | 活动命令期间的下一帧预读参数有效。 |
| `lookahead_q0` | 输出 | 32 | 下一帧预读的累加维度起点。 |
| `lookahead_column` | 输出 | 32 | 下一帧预读的驻留方向起始位置。 |
| `lookahead_cols` | 输出 | 32 | 下一帧预读的驻留方向有效行数。 |
| `lookahead_count_k` | 输出 | 32 | 下一帧预读的累加维度元素数。 |

`IDLE && start` 接收任务；维度、复用和窗口不得为零，窗口不得超过 `FRAME_COUNT`，非零 `slice_tiles` 必须是二的幂且不超过 `reuse_rows`。配置错误直接进入 `COMPLETE`。准备阶段经过 `PREPARING`、可选的 `PREPARE_PARTS`、`PREPARE_CAPS`、`PREPARE_PRODUCTS` 和 `PREPARE_TARGET`，之后开放帧并轮询活动帧。

命令通过 `command_valid && command_ready` 接收，直到 `command_active && command_complete` 才更新帧进度。若 `command_valid && command_pressure` 同时发生，压力分支优先于接收；可恢复时收缩开放窗口或转入 `DRAINING`，否则以 `2'b10` 完成。预读结果经过四级有效寄存，仅在命令活动期间有效。`COMPLETE` 保持 `done_valid`，直到 `done_ready`。

![容量压力处理](../figures/control/scheduler-pressure-flow.png)

[编辑容量压力处理图](../figures/control/scheduler-pressure-flow.drawio)。图中恢复条件为 `command_buffer_recoverable`；开放帧命令由 `command_buffer_opening` 标识。`DRAINING` 仅在 `command_active && command_complete && active_final` 时返回 `SWEEPING`。

### 帧命令握手示例

![帧命令接收与完成时序](../figures/control/timing/scheduler-command.png)

[可编辑时序源](../figures/control/timing/scheduler-command.json5) · [SVG](../figures/control/timing/scheduler-command.svg) · [离线交互页面](../figures/control/timing/scheduler-command.html)

示例中 `command_pressure` 保持低电平；接收方先暂停两个周期，然后在上升沿 4 接收命令。活动标志在该边沿后置位；上升沿 7 采样到 `command_complete` 后清除。图中斜线区域表示该示例不限定命令字段值；等待及执行周期数由实际接收方和执行过程决定。

## 调度组合辅助模块

以下三个组合辅助模块用于配合 `ps_window_scheduler` 完成物理存储容量检查、候选归并及优先级仲裁。

### `ps_capacity_limits`

根据静态参数构建容量表。每行按四个 128 位字计算，表项为 `min(p_max_rows, floor(banks × floor((p_bank_bytes/16)/frames)/4))`。支持的存储体数量为 `p_total_banks-1`、`p_total_banks-2` 和 `p_total_banks-4`。`i_frames` 为零时 `o_frames_fit` 为高；`i_bank_count` 为零时两个输出均为高。

| 信号 | 方向 | 位宽 | 含义 |
|---|---|---|---|
| `i_frame_rows` | 输入 | `p_rows_width` | 一个待保留部分和帧的有效行数。 |
| `i_frames` | 输入 | `p_frames_width` | 同时保留的部分和帧数，用于索引容量表。 |
| `i_bank_count` | 输入 | 32 | 分配给部分和的物理存储块数。 |
| `i_frame_slice_tiles` | 输入 | 32 | 单条帧命令沿流式行方向处理的矩阵块数。 |
| `i_use_frame_commands` | 输入 | 1 | 置位时允许切片块数参与单命令容量检查。 |
| `o_frames_fit` | 输出 | 1 | 全部活动帧的行数满足所选存储体的容量，或满足上述空集合条件。 |
| `o_admission_fit` | 输出 | 1 | 单命令行数或允许的切片块数满足容量，或存储体数量为零。 |

### `ps_scheduler_any`

该模块按六输入归并树计算候选标记的逻辑或。

| 信号 | 方向 | 位宽 | 含义 |
|---|---|---|---|
| `i_value` | 输入 | `p_width` | 需要归并的候选标记向量。 |
| `o_any` | 输出 | 1 | 至少一个输入标记有效时为高。 |

### `ps_scheduler_priority`

该模块选择最低编号的有效候选；无候选时输出零，使用方须独立检查是否存在候选。

| 信号 | 方向 | 位宽 | 含义 |
|---|---|---|---|
| `i_eligible` | 输入 | `p_frames` | 各候选帧的可调度标记。 |
| `o_id` | 输出 | `p_id_width` | 最低编号的有效候选帧编号。 |
