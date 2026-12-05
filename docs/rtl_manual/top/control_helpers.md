# 任务接收与帧控制辅助模块

[返回 NPU 顶层索引](../top.md)

## 功能

下列模块均为组合逻辑，输入变化后经组合传播延迟产生输出。

| 模块 | 功能 |
| --- | --- |
| `npu_task_accept_qualify` | `i_accept_ready`、`i_abort_idle`、运行模式、`i_fault[4:0]` 与卷积错误生成 `o_ready`、`o_fault`；硬件支持且 `i_calc_start && o_ready && i_vector_enable && !i_conv_enable` 时生成 `o_vector_start`。 |
| `npu_frame_row_tiles` | `i_rows[31:0]` 产生 `o_tiles[31:0]`，计算 `(i_rows + p_tile_size - 1) >> p_tile_shift`，加法按 32 位回绕。 |
| `npu_packed_extent` | `i_dimension`、`i_packed` 选择原始维度或 `(dimension + p_size - 1) >> p_size_shift`，输出低 32 位。 |
| `npu_frame_complete_select` | 帧模式输出 `i_frame_active && i_frame_eligible && (i_store_seen || i_store_complete)`；直接模式输出 `i_output_complete`。 |

## 模块端口

类型、位宽、数组维度及默认输入值使用 RTL 原始表达式。

### `npu_task_accept_qualify`

来源：[`npu_task_accept_qualify.sv`](../../../rtl/npu/top/npu_task_accept_qualify.sv)。

| 方向 | 端口声明 | 含义 |
| --- | --- | --- |
| input | `wire logic i_accept_ready` | 已保存的检查结果，表示后台空闲且可以接收任务 |
| input | `wire logic i_abort_idle` | 当前中止控制器处于空闲状态 |
| input | `wire logic i_run_conv` | 当前运行任务使用卷积窗口读取 |
| input | `wire logic i_run_vector` | 当前运行任务使用向量引擎 |
| input | `wire logic i_conv_error` | 卷积窗口读取模块报告错误 |
| input | `wire logic [4:0] i_fault` | 容量、共享存储、总线及矩阵完成错误 |
| input | `wire logic i_calc_start` | 调用方提交新任务 |
| input | `wire logic i_vector_enable` | 待提交任务选择向量引擎 |
| input | `wire logic i_conv_enable` | 待提交任务选择矩阵卷积模式 |
| output | `logic o_ready` | 当前周期允许接收新任务 |
| output | `logic o_vector_start` | 当前周期正式提交向量任务 |
| output | `logic o_fault` | 当前运行任务的完整故障状态 |

### `npu_frame_row_tiles`

来源：[`npu_frame_row_tiles.sv`](../../../rtl/npu/top/npu_frame_row_tiles.sv)。

| 方向 | 端口声明 | 含义 |
| --- | --- | --- |
| input | `wire logic [31:0] i_rows` | 当前帧的完整行数 |
| output | `logic [31:0] o_tiles` | 加入分块余量并移位后的分块数 |

### `npu_packed_extent`

来源：[`npu_packed_extent.sv`](../../../rtl/npu/top/npu_packed_extent.sv)。

| 方向 | 端口声明 | 含义 |
| --- | --- | --- |
| input | `wire logic [p_dimension_width-1:0] i_dimension` | 原始矩阵维度 |
| input | `wire logic i_packed` | 选择分块存储的维度换算 |
| output | `logic [31:0] o_extent` | 换算后用于范围乘法的维度 |

### `npu_frame_complete_select`

来源：[`npu_frame_complete_select.sv`](../../../rtl/npu/top/npu_frame_complete_select.sv)。

| 方向 | 端口声明 | 含义 |
| --- | --- | --- |
| input | `wire logic i_frame_mode` | 当前任务使用部分和帧调度 |
| input | `wire logic i_frame_active = 1'b1` | 当前帧命令已经接收且尚未完成 |
| input | `wire logic i_frame_eligible` | 当前帧已启动且计算、输出条件均满足 |
| input | `wire logic i_store_seen` | 已保存当前帧的部分和完成状态 |
| input | `wire logic i_store_complete` | 当前周期收到部分和完成通知 |
| input | `wire logic i_output_complete` | 普通任务的输出完成状态 |
| output | `logic o_complete` | 当前执行任务满足完成条件 |
