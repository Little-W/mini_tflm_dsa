# 任务配置

下文的 WS 表示权重驻留数据流，IS 表示输入驻留数据流；前者在脉动阵列中保留权重，后者保留输入激活。

[返回 NPU 顶层索引](../top.md)

[`npu_task_configuration.sv`](../../../rtl/npu/top/npu_task_configuration.sv) 负责锁存矩阵尺寸、数据流模式、数据格式与复用参数，并在三阶段流水线内完成共享片上存储容量合法性校验（含顶部片上共享暂存区（Scratchpad）`i_cfg_scratch_banks` 扣除）、卷积读取地址范围计算、单分组直通判定以及帧命令调度参数派生。`o_cfg_valid_q[2:0]` 指示三个准备阶段的有效状态；阶段 2 内部执行 8 拍容量相位迭代（`cfg_capacity_phase` 由 0 计至 7），最终输出 `o_cfg_stage2_fire` 时要求 `cfg_capacity_phase == 7` 且矩阵控制器（`i_ctrl_sa_ready`）与帧调度器（`i_frame_scheduler_ready`）同时就绪。配置阶段对外输出的字段视图已收敛为单副本信号（`o_cfg_ia_reuse`、`o_cfg_n`、`o_cfg_stream_k`、`o_cfg_stream_m`、`o_cfg_w_reuse`），不再复制三份阶段数组。

![任务配置三阶段流水线与共享乘法器复用架构](../figures/top/task-configuration-flow.png)

[编辑任务配置图](../figures/top/task-configuration-flow.drawio)

## 资源瘦身与时序收敛机制

经过共享算术复用、异步复位裁剪与进位链重构后，`npu_task_configuration` 的综合资源与关键路径指标收敛如下：

| 优化维度 | 优化前 | 优化后 | 硬件实现机理 |
| --- | ---: | ---: | --- |
| DSP48E1 乘法器数量 | 5 | 4 | 阶段 2 时分复用第 4 路 16×16 共享乘法器（`cfg_mul_a[3]` / `cfg_mul_b[3]`）计算 `ps_rows_bounded * ps_frames_bounded`，移除专用第 5 路乘法器 |
| 带异步复位触发器（FDCE） | 557 | 41 | 仅控制、状态与有效标志寄存器保留 `negedge rst_n`，纯配置载荷与中间乘积寄存器转为无复位 FDRE |
| 最大组合逻辑级数 | 13 级 | 11 级 | 原生进位链替代手写前缀/比较函数，相位 0 提前寄存合法性标志，末段 32×32 乘积采用 16 位进位选择输出 |

具体电路优化细节如下：

1. **四路 16×16 共享乘法器跨阶段复用（DSP 5 → 4）**：模块例化 4 路 16×16 共享乘法器通道 `cfg_mul_a[0:3] * cfg_mul_b[0:3]`。在阶段 0 与阶段 1，4 路通道用于拆解 32×32 右操作数地址跨度与卷积权重字节数；在阶段 2 的容量迭代期间，前 3 路处于空闲，模块复用第 4 路乘法器（索引 3）计算单帧所需部分和行数与窗口帧数的乘积 `ps_rows_bounded * ps_frames_bounded`，使整模块 DSP 占用由 5 个降至 4 个。
2. **异步复位按控制/载荷分层裁剪（FDCE 557 → 41）**：仅对影响开机复位安全与状态机初始态的 41 位控制寄存器保留异步复位 `negedge rst_n`，包括 `o_cfg_valid_q_int`、`cfg_capacity_phase`、`o_shared_ia_banks_q_int`、`active_ps_bank_count_q`、`shared_allocation_invalid_q`、`o_use_frame_commands_s2_int` 与 `o_direct_output_cfg_int`。所有在有效信号门控下写入的配置载荷、派生维度、复用数与中间乘积寄存器（如 `configuration`、`cfg_ps_rows_s1`、`cfg_ps_frames_s1`、`cfg_ps_required_s2`、`o_run_*_int`、`o_stream_*_int`、`o_ia_reuse_num_eff_int`、`o_w_reuse_num_eff_int`、`o_frame_slice_tiles_s2_int`、`o_ps_admission_rows_int`、`o_tiling_invalid_int`、`o_frame_config_error_int`、`ext_r_legal_q`、`ext_w_legal_q` 等）均移除异步复位，综合映射为无复位 FDRE，从而减少全局复位网络扇出。
3. **关键路径组合级数压减（13 级 → 11 级）**：模块使用原生进位链算术替代手写 `unsigned_sum_le`、`unsigned_compare` 与 `parallel_prefix_add` 函数；在 `cfg_capacity_phase == 0` 提前寄存扩展复用合法性标志 `ext_r_legal_q` 与 `ext_w_legal_q`，切断容量判定的深层组合锥；使用位拼接 `{cfg_ps_r_s0, {p_size_shift{1'b1}}}` 直接构造 `cfg_ps_rows_s1` 替代移位加减；同时将 32×32 右操作数乘积按流水段拆分寄存（`rhs_ll_lh_lo_q`、`rhs_mid_lo_q`、`rhs_hi_lo_q`），末段通过 16 位进位选择（`rhs_seg3_final`）输出 33 位卷积地址上界。

## 具体数值与分区校验举例

以一次 `64 × 144 × 64`（`i_k=64`、`i_n=144`、`i_m=64`）的 8 位卷积任务为例，假设输入激活驻留于片上暂存区（`i_lhs_base = 0xF000_C000`），权重位于主存（`i_rhs_base = 0x1004_0000`），输出写回暂存区（`i_dst_base = 0xF000_E000`），且动态分区配置为 `i_cfg_scratch_banks = 2`（扣除顶部 Bank 6–7 共 16 KiB 作为暂存区）、`i_cfg_shared_ia_banks = 2`（分配 Bank 0–1 共 16 KiB 作为 IA 缓存）：

1. **阶段 0 与阶段 1（地址跨度与权重范围派生）**：四路 16×16 共享乘法器并行计算 `rhs` 与卷积权重、偏置及逐通道量化参数（`o_conv_range_base[0:3]` / `o_conv_range_end[0:3]`）的合法地址上界，同时通过位拼接 `{cfg_ps_r_s0, {p_size_shift{1'b1}}}` 生成单帧部分和行数 `cfg_ps_rows_s1`。
2. **阶段 2（8 拍容量迭代与第 4 路乘法器复用）**：在 `cfg_capacity_phase == 0` 提前寄存 `ext_r_legal_q` 与 `ext_w_legal_q`；随后复用第 4 路共享乘法器（`cfg_mul_a[3] * cfg_mul_b[3]`）计算 `ps_rows_bounded * ps_frames_bounded`，确认剩余 `8 - 2 - 2 = 4` 个物理存储体（Bank 2–5 共 32 KiB，`o_active_ps_bank_count = 4`）足以容纳部分和帧，置位 `o_shared_allocation_invalid = 0`。当 `cfg_capacity_phase == 7` 且 `i_ctrl_sa_ready && i_frame_scheduler_ready` 成立时，拉高 `o_cfg_stage2_fire` 将任务交付执行。

## 模块端口

类型、位宽、数组维度及默认输入值均与 [`npu_task_configuration.sv`](../../../rtl/npu/top/npu_task_configuration.sv) 源码声明一致。

### `npu_task_configuration`

| 方向 | 端口声明 | 含义 |
| --- | --- | --- |
| input | `wire [p_reg_width-1:0] i_bias_base` | 偏置数组的字节基址。 |
| input | `wire i_cfg_16bits_ia` | 输入激活采用十六位元素。 |
| input | `wire i_cfg_16x8` | 选择十六位输入与八位权重的计算格式。 |
| input | `wire [p_reg_width-1:0] i_cfg_col_groups` | 驻留维度的分块组数，WS 对应输出列，IS 对应输出行。 |
| input | `wire [p_reg_width-1:0] i_cfg_col_tail_tiles` | 最后一个驻留维度分组的有效分块数。 |
| input | `wire conv_im2col_pkg::conv_cfg_t i_cfg_conv` | 卷积的图像、卷积核及步长配置。 |
| input | `wire i_cfg_conv_enable` | 启用卷积窗口展开。 |
| input | `wire i_cfg_dataflow_mode` | 请求的数据流模式，置位选择输入驻留。 |
| input | `wire i_cfg_dataflow_mode_eff` | 经过能力配置筛选的数据流模式。 |
| input | `wire [p_reg_width-1:0] i_cfg_ia_reuse_num` | 流式操作数分块的复用数量。 |
| input | `wire i_cfg_rhs_tile_packed` | 右操作数采用分块打包存储。 |
| input | `wire [p_reg_width-1:0] i_cfg_row_groups` | 流式维度的分块组数，WS 对应输出行，IS 对应输出列。 |
| input | `wire [p_reg_width-1:0] i_cfg_row_tail_tiles` | 最后一个流式维度分组的有效分块数。 |
| input | `wire [31:0] i_cfg_shared_ia_banks` | 为输入激活分配的共享存储分组数。 |
| input | `wire [p_shared_physical_banks_width-1:0] i_cfg_scratch_banks = '0` | 分配给顶部跨层暂存区的物理存储体数量。 |
| input | `wire i_cfg_start_event` | 本周期接收任务配置的事件。 |
| input | `wire [p_reg_width-1:0] i_cfg_w_reuse_num` | 驻留操作数分块的复用数量。 |
| input | `wire clk` | 模块工作时钟。 |
| input | `wire conv_im2col_pkg::conv_cfg_t i_conv_cfg_q` | 已保存的卷积配置。 |
| input | `wire rst_n` | 低有效异步复位输入。 |
| input | `wire i_ctrl_sa_ready` | 矩阵调度控制器允许接收任务。 |
| input | `wire [p_reg_width-1:0] i_dst_base` | 输出矩阵的字节基址。 |
| input | `wire [p_reg_width-1:0] i_dst_row_stride_b` | 输出矩阵相邻行的字节间隔。 |
| input | `wire i_frame_mode_q` | 当前任务采用帧调度方式。 |
| input | `wire i_frame_scheduler_ready` | 帧调度器允许接收新任务。 |
| input | `wire [p_reg_width-1:0] i_k` | 矩阵计算的输出行数。 |
| input | `wire [p_reg_width-1:0] i_lhs_base` | 左操作数矩阵的字节基址。 |
| input | `wire [p_reg_width-1:0] i_lhs_row_stride_b` | 左操作数相邻行的字节间隔。 |
| input | `wire signed [p_reg_width-1:0] i_lhs_zp` | 左操作数的量化零点。 |
| input | `wire [p_reg_width-1:0] i_m` | 矩阵计算的输出列数。 |
| input | `wire [p_reg_width-1:0] i_n` | 矩阵计算的归约长度。 |
| input | `wire [31:0] i_ps_control_q` | 已保存的部分和容量及格式控制字段。 |
| input | `wire signed [p_reg_width-1:0] i_q_mult_pt` | 逐张量量化乘数或逐通道乘数数组地址。 |
| input | `wire signed [p_reg_width-1:0] i_q_shift_pt` | 逐张量量化移位量或逐通道移位数组地址。 |
| input | `wire [p_reg_width-1:0] i_rhs_base` | 右操作数矩阵的字节基址。 |
| input | `wire [p_reg_width-1:0] i_rhs_col_stride_b` | 右操作数相邻列的字节间隔。 |
| input | `wire signed [p_reg_width-1:0] i_rhs_zp` | 右操作数的量化零点。 |
| input | `wire i_run_conv` | 当前已接收任务采用卷积模式。 |
| input | `wire i_run_lhs_tile_packed` | 当前任务的左操作数采用分块打包存储。 |
| input | `wire i_run_rhs_tile_packed` | 当前任务的右操作数采用分块打包存储。 |
| input | `wire i_use_per_channel` | 请求使用逐通道量化参数。 |
| input | `wire i_use_per_channel_eff` | 经过能力配置筛选的逐通道量化使能。 |
| input | `wire i_vector_start_fire` | 本周期开始向量任务的事件。 |
| output | `wire [31:0] o_active_ia_cache_blocks` | 当前配置可使用的输入激活缓存块数。 |
| output | `wire [31:0] o_active_ps_bank_count` | 当前配置可使用的部分和存储分组数。 |
| output | `wire [31:0] o_active_ps_bank_depth` | 每个部分和存储分组的可用深度。 |
| output | `wire [p_reg_width-1:0] o_cfg_ia_reuse` | 当前配置阶段的流式操作数分块复用数量。 |
| output | `wire [p_reg_width-1:0] o_cfg_n` | 当前配置阶段的归约长度。 |
| output | `wire o_cfg_stage2_fire` | 配置准备的第三阶段完成事件。 |
| output | `wire [p_reg_width-1:0] o_cfg_stream_k` | 当前配置阶段的流式维度长度，WS 为输出行数，IS 为输出列数。 |
| output | `wire [p_reg_width-1:0] o_cfg_stream_m` | 当前配置阶段的驻留维度长度，WS 为输出列数，IS 为输出行数。 |
| output | `wire [2:0] o_cfg_valid_q` | 三个配置准备阶段的有效标志。 |
| output | `wire [p_reg_width-1:0] o_cfg_w_reuse` | 当前配置阶段的驻留分块复用数量。 |
| output | `wire o_single_group_bypass` | 单分组直通判定标志（供操作数读取缓存桥使用）。 |
| output | `wire [31:0] o_conv_range_base [4]` | 权重、偏置、乘数和移位数组的四个读取起始地址。 |
| output | `wire [32:0] o_conv_range_end [4]` | 四个允许读取区间的右端地址（不包含该地址）。 |
| output | `wire o_direct_output_cfg` | 当前配置允许将最终结果直接送入输出处理。 |
| output | `wire [1:0] o_frame_config_error` | 帧调度所需的配置或容量检查失败。 |
| output | `wire [31:0] o_frame_slice_tiles_s2` | 已保存的单条帧命令沿流式维度处理的分块数。 |
| output | `wire [p_reg_width-1:0] o_ia_reuse_num_eff` | 当前容量允许的流式操作数分块复用数量。 |
| output | `wire [p_ps_row_count_width-1:0] o_ps_admission_rows` | 单帧在部分和存储中需要预留的行数。 |
| output | `wire o_run_16x8` | 当前任务采用十六位乘八位格式。 |
| output | `wire o_run_compact` | 当前任务使用紧凑的八位输入存储。 |
| output | `wire signed [p_reg_width-1:0] o_run_compact_offset` | 紧凑输入存储采用的数值偏移。 |
| output | `wire o_run_is_mode` | 当前任务采用输入驻留数据流。 |
| output | `wire [p_reg_width-1:0] o_run_k` | 已保存的矩阵输出行数。 |
| output | `wire [p_reg_width-1:0] o_run_m` | 已保存的矩阵输出列数。 |
| output | `wire [p_reg_width-1:0] o_run_n` | 已保存的矩阵归约长度。 |
| output | `wire o_run_use_16bits` | 当前任务的输入元素为十六位。 |
| output | `wire o_shared_allocation_invalid` | 输入激活与部分和的共享容量分配无效。 |
| output | `wire [31:0] o_shared_ia_banks_q` | 当前任务分配给输入激活的共享存储分组数。 |
| output | `wire [p_reg_width-1:0] o_stream_k` | 运行时流式维度长度，WS 为输出行数，IS 为输出列数。 |
| output | `wire [p_reg_width-1:0] o_stream_m` | 运行时驻留维度长度，WS 为输出列数，IS 为输出行数。 |
| output | `wire o_tiling_invalid` | 任务的分块数量或边界配置无效。 |
| output | `wire o_use_frame_commands_s2` | 配置第三阶段选择帧命令调度。 |
| output | `wire [p_reg_width-1:0] o_w_reuse_num_eff` | 当前容量允许的驻留分块复用数量。 |
