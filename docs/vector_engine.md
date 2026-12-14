# 向量计算引擎架构与控制规范

向量计算引擎（Vector Compute Engine，简称 VCE）通过任务描述符与内存映射寄存器（MMIO）接收完整算子任务，在深度可分离卷积（DW）、空间池化、量化逐元素加法、Softmax 与基础向量运算之间复用处理单元（PE）、直接内存访问（DMA）、累加状态与写回接口。完整神经网络处理器（NPU）默认配置 16×16 脉动阵列与 16 个向量处理单元，AXI4 数据总线支持 32 位与 64 位（FPGA 与统一 64 KiB 配置默认采用 64 位）。向量计算引擎与矩阵通路共用 DMA、窗口缓存、`vec_requant` 重量化流水线以及片上统一共享静态随机存取存储器（SRAM）。

## 算子支持范围

| 操作编码名 | 数值编码 | 输入数据类型 | 输出数据类型 | 主要约束条件 |
| --- | ---: | --- | --- | --- |
| `DW_S8` | 0 | 8 位有符号输入与权重、32 位偏置（支持 16 位空间扩展） | 8 位有符号（或 16 位） | 通道倍率为 1，卷积核面积不超过 49 |
| `AVGPOOL_S8` | 1 | 8 位有符号（支持 16 位空间扩展） | 8 位有符号（或 16 位） | 窗口面积不超过 256 |
| `MAXPOOL_S8` | 2 | 8 位有符号（支持 16 位空间扩展） | 8 位有符号（或 16 位） | 窗口面积不超过 256 |
| `MINPOOL_S8` | 3 | 8 位有符号 | 8 位有符号 | 窗口面积不超过 256 |
| `VEC_SUM` | 4 | 8 位或 16 位有符号 | 单个 32 位有符号整数 | 按向量长度分段累加 |
| `VEC_MAX` | 5 | 8 位或 16 位有符号 | 单个 32 位有符号整数 | 仅比较有效元素 |
| `VEC_MIN` | 6 | 8 位或 16 位有符号 | 单个 32 位有符号整数 | 仅比较有效元素 |
| `VEC_DOT` | 7 | 两个同类型向量 | 单个 32 位有符号整数 | 逐元素相乘后累加 |
| `VEC_HADAMARD` | 8 | 两个同类型向量 | 32 位有符号向量 | 逐元素相乘 |
| `ADD_S8` | 9 | 两个 8 位（或 16 位）有符号向量 | 8 位（或 16 位）有符号向量 | 支持独立输入与输出重量化 |
| `SOFTMAX_S8` | 10 | 8 位有符号向量与 Q31 指数查找表 | 8 位有符号向量 | 单行深度不超过 `TILE` |

图像张量采用 NHWC 内存布局，深度卷积权重采用 `[Kh, Kw, C]` 布局。单条图像命令处理一个批次，NMSIS 驱动按批次顺序提交多批次任务。等形状逐元素加法将连续张量展平为一维向量并保持原始元素顺序，广播加法由 TFLM 通用软件内核执行。`VEC_SUM` 与 `VEC_DOT` 的 32 位累加结果按 `2^32` 取模，`VEC_MAX` 与 `VEC_MIN` 执行有符号比较。

软件接口定义的深度卷积核面积上限为 `DSA_DW_MAX_TAPS = 49`，池化窗口面积上限为 `DSA_POOL_MAX_TAPS = 256`。默认硬件 `POOL_MAX_TAPS = 256` 可覆盖 DS-CNN 的 25×5 平均池化、ResNet-8 的 8×8 平均池化及 16×16 窗口。驱动在提交前同时检查软件上限与设备公布的能力寄存器：当 `CAPS[4]` 置位时从 `NPU_REG_POOL_MAX_TAPS` 读取池化窗口上限，否则读取 `CAPS[23:16]`。池化算子要求输入输出零点均为 0、膨胀系数为 1，且每个输出窗口至少包含 1 个有效输入元素。

## 零先写后读冲突地址重叠判定与错误拦截机制

为配合片上统一 64 KiB 暂存区实现跨层无搬移张量复用，[`vector_control.sv`](../rtl/npu/conv/vector/vector_control.sv) 中的 `vector_config_check` 模块在 `RANGE_COMPARE` 阶段对源操作数与目的输出地址区间实施了放宽后的零先写后读冲突（Zero-WAR）安全重叠判定，并对非法重叠或配置错误通过 `err = 2'b01` 实施执行前硬拦截。

### 区间遍历与安全重叠判据

在 `RANGE_SELECT`、`RANGE_ADD` 与 `RANGE_COMPARE` 状态中，检查器先计算输出区间 `[output_base, output_end_q)`（`range_index = 0`），再依次检查 5 个只读源/参数区间：`range_index = 1`（`input_base`）、`2`（`rhs_base`，对应深度卷积权重、二元向量右操作数或 Softmax 查找表）、`3`（`bias_base`）、`4`（`multiplier_base`）与 `5`（`shift_base`）。

设当前受检区间为 `[range_base_q, range_end_q)`，令差值 `range_delta_q = {1'b0, range_base_q} - {1'b0, cfg.output_base}`，则 `output_le_range = !range_delta_q[32]` 表示 `output_base <= range_base_q`，低 32 位 `range_delta_val = range_delta_q[31:0]` 表示 `range_base_q - output_base`。当源区间与输出区间不满足完全分离（即既不满足 `output_base >= range_end_q`，也不满足 `range_base_q >= output_end_q`）时，仅当满足以下四类 `safe_overlap_ok` 条件之一时允许放行：

| 算子类别 | 信号名 | 允许重叠的源区间 | 零先写后读冲突判定条件 |
| --- | --- | --- | --- |
| 逐元素加法（`ADD_S8` / `ADD_S16`） | `add_overlap_ok` | `range_index == 1` 或 `2`（`input_base` / `rhs_base`） | `output_base <= range_base`（覆盖完全原位与目的基址在前的前向滑动重叠） |
| Softmax（`SOFTMAX_S8`） | `softmax_overlap_ok` | `range_index == 1`（`input_base`） | `output_base <= input_base`；指数查找表（`range_index == 2`）须与输出严格分离 |
| 空间算子（`DW_S8` 及三种空间池化） | `spatial_overlap_ok` | `range_index == 1`（`input_base`） | 同时满足：`output_base <= input_base`、`output_w <= input_w`、安全余量未溢出且 `input_base - output_base >= safe_margin_bytes_q`，且在 `input_c > TILE` 时满足通道字节对齐 `spatial_delta_c_aligned` |
| 片上零阶优化模式（`i_zo_vpu_mode`） | `zo_overlap_ok` | `zo_ema`（`2'b01`）对应 `range_index == 1`；`zo_upd`（`2'b10`）对应 `range_index == 2` | 严格原位重叠 `output_base == range_base`（`exact_inplace`） |

空间算子的安全余量 `safe_margin_bytes_q` 在 `CALCULATE / CAPTURE` 阶段（`phase = 8, 9`）动态求值：

- 当满足步长下采样条件 `spatial_stride_zero_margin`（`stride_h >= 2`、`stride_w >= 2`、`pad_top < stride_h` 且 `pad_left < stride_w`）时，读取坐标推进速度始终高于写入位置，硬件直接置 `safe_margin_bytes_q = 0`；
- 其他空间配置下，安全余量像素数为 `safe_margin_pixels = pad_top * input_w + pad_left`，再乘以输入通道数 `input_c`（16 位模式左移 1 位）得到 `safe_margin_bytes_q`；
- 当多通道分块（`input_c > TILE`）时，通道字节对齐条件 `spatial_delta_c_aligned` 要求 `range_delta_val == safe_margin_bytes_q`，或单像素通道字节数 `spatial_c_bytes` 为 2 的整数次幂且 `range_delta_val` 按 `spatial_c_bytes` 对齐，避免前一通道组写回覆盖后续通道组尚未读取的输入像素。
- 深度卷积的权重、偏置、乘数与移位参数区间（`range_index = 2..5`）始终要求与输出区间严格不相交。

### 配置错误 `err = 2'b01` 拦截流程

在 `RANGE_COMPARE` 阶段，若任意已启用区间存在以下情形之一，硬件立即置位 `error_int` 并跳转至 `COMPLETE`：

1. 区间字节数为 0 或字节数计算溢出（`!range_size_ok`）；
2. 末地址超过 32 位地址空间上界（`range_end_q[32] == 1`）；
3. 源区间与输出区间存在交集，且不满足 `safe_overlap_ok`。

主控制器 `vector_engine_control` 在 `CHECK_WAIT` 状态检测到 `config_check_done && config_check_error` 后，在组合逻辑 `error_local` 中将任务错误码置为 `2'b01`（配置错误），直接跳过后续 DMA 装载与计算状态进入结束响应，不向片上暂存区或外部主存发起任何读写事务。平均池化在 `QUANT_INIT` 阶段若检测到某输出窗口有效元素数 `valid_taps == 0` 同样上报 `2'b01`；而运行期 DMA 读/写错误、窗口响应故障、共享存储冲突错误与 S16 后端故障则经由 `vector_engine_error_select` 的 `i_override` 通道以高优先级上报 `2'b10`（运行期错误）。

## 逐元素加法突发快速通路与子系统协作

对于未与前级卷积融合的独立逐元素 8 位加法层（例如残差网络分支汇聚），[`vector_subsystem.sv`](../rtl/npu/conv/vector/vector_subsystem.sv) 在通用 `vector_engine` 旁并联了专用突发单元 `vector_add_s8_burst`，直接复用 `vec_requant` 的并行量化流水线执行高吞吐向量加法。

### `vector_add_s8_burst` 架构演进与当前实现

该突发快速通路初版按 128 字节（16 拍 64 位 AXI4 突发，对应 32 组 × 4 通道）组织片内输入与累加缓冲；随后在面向 ASIC 面积与 Artix-7 FPGA 组合逻辑级数（目标不超过 13 级）的协同优化中，收敛为当前 RTL 中的 **64 字节（`CHUNK_BEATS = 8`，即 8 拍 64 位数据）双子批次交错突发结构**，在保留高突发带宽的同时将单元触发器总量缩减约 77%，并将主路径与准入检查逻辑收敛至目标时序深度内：

- **准入判定与寄存器切分（`add_burst_eligible_q`）**：`vector_subsystem` 在任务启动前对当前 MMIO 配置逐拍寄存准入标志 `add_burst_eligible_q`，切断启动组合级联。进入快速通路须同时满足：`p_bus_width == 64`、`p_add_lanes == 4`、非零阶模式（`i_zo_vpu_mode == 2'b00`）、8 位 `ADD_S8` 算子、`input_base` / `rhs_base` / `output_base` 三基址 8 字节对齐、向量长度 8 字节对齐且处于 `[16 B, 16 MiB)` 范围内、高位地址不溢出（`addb_no_ovf`）、满足 21 位紧凑无重叠判据（`addb_no_olp`，确保目的区间与两个输入区间互不相交）以及全部标量量化参数合法（`addb_params_ok`）。不满足准入条件的 `ADD_S8` 任务（含允许安全重叠的原位/滑动加法与非对齐任务）自动透传至通用 `vector_engine` 执行。
- **4 KiB 边界自适应裁剪**：状态 `ST_PREP` 依据 `cur_a_q`、`cur_b_q` 与 `cur_o_q` 的低 12 位计算各通道距 4 KiB 页边界的剩余拍数，与剩余总拍数 `rem_beats_q` 取最小值作为本次突发拍数 `n_beats_c`（1 至 8 拍），确保单次 AXI4 读/写突发均不跨越 4 KiB 边界。
- **紧凑缓冲与预读流水**：状态机依次经 `ST_RD_A_REQ / ST_RD_A_WT` 与 `ST_RD_B_REQ / ST_RD_B_WT` 读入最多 8 拍（64 字节）操作数至 `buf_a_lo/hi` 与 `buf_b_lo/hi`，随后在 `ST_RUN` 中将最多 16 组（每组 4 通道）拆分为 2 个子批次（`sb_q = 0..1`，每子批次 `SUB_GROUPS = 8` 组），按 `phase_q = 0`（输入 1 重量化 `S0`）、`1`（输入 2 重量化 `S1`）、`2`（和值输出重量化 `S2`）顺序无气泡交错发射。模块仅保留 8 项 4 通道 32 位累加缓冲 `buf_acc`，并在跟踪移位寄存器第 6 拍提前将 `buf_acc[pipe_slot_q[5]]` 预读至寄存器 `acc_wb_rd_q`，将 8:1 读多路选择与 32 位加法器分隔至相邻时钟周期；最终 `S2` 阶段的 8 位输出原地写回 `buf_a_lo/hi`，经 `ST_WR_REQ / ST_WR_DATA / ST_WR_WT` 单次突发写回内存。

### 与 `vec_requant.sv` 的流水协作

[`vec_requant.sv`](../rtl/npu/writeback/requant/vec_requant.sv) 采用主动窄拉取（Fetch）重量化流水线，将计算阵列尺寸 `VLEN` 与量化并行度 `p_compute_lanes` 解耦，同时通过三组互斥复用接口服务向量子系统：

1. **并行 `ADD_S8 / ADD_S16` 复用接口（`i_vec_add_*`）**：在 `vector_subsystem` 中，`vector_add_s8_burst` 与通用 `vector_engine` 通过 `add_burst_active_q` 互斥驱动 `o_vec_add_en`、`o_vec_add_valid`、`o_vec_add_value[p_add_lanes]`、`o_vec_add_multiplier`、`o_vec_add_shift`、`o_vec_add_offset`、`o_vec_add_min` 与 `o_vec_add_max`。`vector_add_s8_burst` 在输出边界设置 1 拍寄存（`vec_add_*_q`），内部 8 级跟踪移位寄存器 `pipe_vld_q` 精确对齐 `vec_requant` 的固定延迟：第 7 拍接收 `i_vec_add_rounded`（`wb_s0` 直接写入 `buf_acc`，`wb_s1` 与预读寄存器 `acc_wb_rd_q` 相加后写回 `buf_acc`），第 8 拍接收裁剪后的 8 位输出 `i_vec_add_s8`（`wb_s2` 原地写回 `buf_a`）。
2. **深度卷积逐通道共享量化接口（`o_dw_quant_req_*` / `i_dw_param_*`）**：深度卷积通过 `i_dw_param_we` 复用 `vec_requant` 空闲的逐通道参数存储（`ws_mul_q` / `ws_amt_q`），与矩阵乘法共用同一条窄拉取重量化通道及 7 级计算流水，返回标签标识目标结果槽。
3. **标量旁路与 S16 标量宽模式接口（`i_vec_scalar_*` / `i_s16_req_*`）**：平均池化、Softmax 与零阶优化模式复用通道 0 的乘法、移位、舍入与钳位逻辑；16 位空间深度卷积通过 `vector_subsystem` 内的 `s16_dw_backend` 与延迟 64 位偏置加法出口寄存器对接 `vec_requant` 的 64 位标量宽模式接口。

### 与 `vector_shared_store.sv` 的存储协作

完整 NPU 在 `SHARED_RAM_ENABLED = 1` 时向向量子系统传入 `p_shared_storage_enable = 1`，通过 [`vector_shared_store.sv`](../rtl/npu/buffers/vector_shared_store.sv) 将向量逻辑存储访问映射至统一 64 KiB 共享静态随机存取存储器，不增加独立片上存储实例。`vector_add_s8_burst` 使用片内紧凑寄存器缓冲 `buf_a / buf_b / buf_acc`，执行期间不占用 `vector_shared_store` 端口；深度卷积与空间算子则通过 `vector_shared_store` 共享底层存储体：

| 数据对象 | 默认尺寸 | 共享配置中的位置 | 生命周期与访问方式 |
| --- | ---: | --- | --- |
| 当前通道段的深度卷积权重 | `49 × 16 × 8 bit = 784 B` | 底部输入激活区，经 IA 端口 0 访问 | 每通道段装载一次，供该通道段全部输出像素复用 |
| 量化前 32 位部分和结果 | `16 × 32 bit = 64 B` | 中部部分和区逻辑行 0，经 4 路 128 位端口并行访问 | 保存已完成像素快照，直至重量化读取完毕 |
| 当前计算累加值 | `16 × 32 bit = 64 B` | 引擎内部 `acc_buf` 工作寄存器 | 随卷积核位置逐拍更新，兼供池化与向量归约使用 |

`vector_shared_store` 接入顶部暂存区块数 `i_cfg_scratch_banks`，按 `avail_banks = p_banks - i_cfg_scratch_banks` 动态校验容量上限：在固定四通道模式（`p_fixed_ps_channels = 1`）下，每块物理存储体已内置 4 条 128 位并行通道，最少仅需保留 1 块部分和存储体（`p_min_ps_banks = 1`），因此可在顶部跨层暂存区占用 6 块（48 KiB）时同时维持 1 块输入激活与 1 块部分和正常运行；轮转模式下最少需保留 4 块部分和存储体（`p_min_ps_banks = 4`）。在 `vector_subsystem` 中，8 位 `vector_engine` 与 16 位 `s16_dw_backend` 通过 `s16_dw_mode_q` 互斥复用 `vector_shared_store` 的部分和读写端口，所有读取响应在请求上升沿后下一拍返回并由底层物理存储输出寄存器保持。

## 计算单元与数据复用机制

### 共享处理单元与标量乘法器

每个 `vector_pe` 包含 1 个 16×16 位乘法器、32 位累加逻辑以及有符号最大值/最小值比较逻辑。`TILE` 决定每通道段暂存元素数，`PE_COUNT` 决定单周期并行处理元素数；完整 NPU 默认 `TILE = 16`、`PE_COUNT = 16`，单周期可提交完整通道段，尾部通过有效通道掩码屏蔽无效通道。深度卷积相邻卷积核位置采用累加反馈，每周期处理一组通道；单像素累加完成后保存结果快照，随后继续计算下一像素。独立实例化 `vector_engine` 时的默认参数为 `PE_COUNT = min(TILE, 8)`、`WINDOW_LANES = 4`、`SHARED_QUANT_ENABLE = 0`、`QUANT_LANES = 1` 与 `SHARED_STORAGE_ENABLE = 0`。

非突发路径下的逐元素加法、平均池化、Softmax 以及本地量化模式下的深度卷积共用 `vector_scalar_multiplier`（或经 `vec_requant` 通道 0 标量旁路复用）。标量乘法器由 4 个 16 位分积组成，保留完整有符号 64 位乘积，分两级寄存输出且每周期可接收一组新操作数。

平均池化采用固定倒数系数与精确余数修正；当有效元素数为 2 的整数次幂时，直接使用移位后的向下取整值并行判定激活边界与最近偶数舍入增量。独立 `vector_softmax` 支持最多 256 个元素，VCE 描述符要求单行深度 `length <= TILE`（完整 NPU 默认 16）。Softmax 在指数响应边沿寄存整数部分与舍入进位，下一周期更新累计值，Xilinx 7 系列 FPGA 路径使用单个 `DSP48E1` 完成累加，输出缩放采用固定 48 位预移位加 18 位商/保护位/舍弃位归并完成最终最近偶数舍入。

### 子系统模块组织

| 模块名 | 主要职责 |
| --- | --- |
| `vector_config_check` | 分阶段校验描述符字段、空间几何尺寸、零先写后读安全重叠及 32 位地址上界 |
| `vector_engine_control` | 维护向量主状态机、循环索引、完成排空与 `2'b01` / `2'b10` 错误码归并 |
| `vector_add_s8_burst` | 64 位 AXI4 / 4 通道对齐 `ADD_S8` 突发快速通路，64 字节双子批次交错调度并直连 `vec_requant` |
| `vector_pe` | 有符号乘加、求和、最大值、最小值与逐元素乘法运算 |
| `vector_scalar_multiplier` | 两级寄存、单拍吞吐的精确 32×32 位有符号乘法器 |
| `vector_round_shift` | 六级固定移位、舍弃位归并与最近偶数舍入流水 |
| `vec_requant` | 矩阵与向量共享的窄拉取逐通道重量化、并行 `ADD_S8/S16` 与标量旁路引擎 |
| `vector_softmax` | 指数查表、累加、定点倒数迭代与输出缩放 |
| `vector_banked_writeback` | 单深直出打包移位写回控制器，支持任意字节偏移对齐与 `WSTRB` 生成 |
| `vector_shared_store` | 共享静态随机存取存储器的权重与 512 位部分和访问适配、同步返回与容量检查 |

### 深度卷积、窗口池化与全局池化

VCE 复用 `conv_im2col_frontend`、DMA 内共享窗口缓存（`IM2COL_CACHE_BYTES`，默认 4 KiB）以及有序窗口描述队列，输入零点在前端扩展为 16 位时修正。`PE_COUNT >= 16` 时输入暂存包含 `4 * TILE` 个有效 16 位项，支持 4 个通道段并行预取；较小 PE 配置包含 `2 * TILE` 个项。深度卷积权重经二维 DMA 命令一次读取当前通道段的全部卷积核位置（行步长等于输入通道数），偏置、乘数与移位数组在等距递增排布时合并为三行或两行连续命令。

当输出尺寸为 1×1、窗口覆盖整个输入、填充为零且膨胀系数为 1 时，引擎启用全局池化模式，按像素顺序分批（每批最多 `2 * TILE` 个元素）线性读入数据并送入共享 PE 累加，避免为大窗口分配整窗缓存。

### DMA 与结果写回

VCE 与矩阵客户端共用 `axi_dual_block_dma`，参数读取与缓存输入读取分别设置允许地址区间，线性读突发自动按 4 KiB 边界与 256 拍上限切分，写路径经 `axi_write_page_guard` 保障 4 KiB 对齐约束。8 位输入、8 位加法操作数与 8 位输出支持任意字节对齐地址（通过 `WSTRB` 保护相邻字节），16 位输入须按 2 字节对齐，32 位参数与输出须按 4 字节对齐，所有张量基址须非零且末尾地址 `base + bytes < 2^32`。

[`vector_subsystem.sv`](../rtl/npu/conv/vector/vector_subsystem.sv) 中的 `vector_banked_writeback` 采用单深直出架构，接收单次打包后的字节或字结果并经双字滑窗按目标字节偏移对齐输出，显著降低 LUT、触发器与控制扇出；S8 与 S16 路径的写回请求在子系统顶层按 `s16_any` 互斥复用同一共享 DMA 写通道。

## 最近偶数舍入数值规则

本节说明本项目 RV32IM 标量软件与当前标准硬件实现共同遵守的数值规则。8 位卷积、深度卷积、全连接、逐元素加法、平均池化及 TFLM Softmax 整数运算统一采用最近偶数舍入（round to nearest, ties to even，简称 RNE）：取距离原值最近的整数，恰好位于两整数中点时选择偶数（如 `0.5 -> 0`、`1.5 -> 2`、`2.5 -> 2`、`-0.5 -> 0`、`-1.5 -> -2`、`-2.5 -> -2`）。

### 8 位整数重量化

设累加值为 `a`，Q31 乘数为 `m`，指数为 `s`：

```text
r = RNE((int64(a) * m) / 2^(31 - s))
y = clamp(r + output_offset, activation_min, activation_max)
```

32 位累加值与 Q31 乘数的乘积保留完整 64 位精度，在最终移位阶段执行单次 RNE 舍入。硬件在加入输出零点与激活裁剪前保持 64 位结果；标量软件先饱和至 32 位有符号整数再执行安全加法与 8 位裁剪，两者在合法 8 位输出范围内结果逐比特一致。乘数须为非负 32 位整数，指数合法范围为 `[-31, 30]`。

### 量化逐元素加法

```text
a = (input1 + input1_offset) * 2^left_shift
b = (input2 + input2_offset) * 2^left_shift
u = RNE(a * input1_multiplier / 2^(31 - input1_shift))
v = RNE(b * input2_multiplier / 2^(31 - input2_shift))
r = RNE((u + v) * output_multiplier / 2^(31 - output_shift))
y = clamp(r + output_offset, activation_min, activation_max)
```

上述三个舍入阶段独立执行。输入零点合法范围为 `[-127, 128]`，输出零点为 `[-128, 127]`，`left_shift` 为 `[0, 22]`，输入指数为 `[-31, 0]`，输出指数为 `[-31, 30]`，三个乘数均为非负 32 位整数。

两个只读输入区间允许彼此重叠。在硬件路径上，输出区间与两个输入区间满足零先写后读安全重叠条件（`output_base <= input_base` 与 `output_base <= rhs_base`）时由通用 `vector_engine` 安全执行，非重叠且 8 字节对齐任务由 `vector_add_s8_burst` 加速执行；违反安全重叠条件时硬件在检查阶段以 `err = 2'b01` 拦截。NMSIS 入口 `riscv_elementwise_add_s8()` 对长度为零且参数合法的调用直接返回成功，能力不满足时回退软件内核，设备忙、超时或硬件报错时返回 `RISCV_NMSIS_NN_NO_IMPL_ERROR`。

### 平均池化与 Softmax 舍入

平均池化输出为 `RNE(sum / valid_count)`，填充元素不计入求和与有效计数。设 `q` 为向零截断的整数商、余数 `r = sum - q * valid_count`：当 `abs(r) > valid_count - abs(r)`，或两者相等且 `q` 为奇数时，将 `q` 沿 `sign(sum)` 方向加 1，否则保持 `q`，随后执行激活裁剪。

NMSIS 的 64 位累加接口采用约简 Q15 系数（`REDUCE_MULTIPLIER(m) = min(RNE(m / 2^16), 32767)`），适用于累加值范围 `[-2^47, 2^47 - 1]` 与指数范围 `[-31, 7]`；TFLM 的 64 位重载直接使用 Q31 系数与多字乘法保留完整精度后执行单次 RNE。Softmax 的输入缩放、定点指数近似、累加缩放、倒数迭代与最终输出缩放均遵守 RNE 规则。

## 软件接口与控制寄存器

公开 C 接口定义于 [`drivers/dsa_vector.h`](../drivers/dsa_vector.h)，实现位于 [`drivers/dsa_vector_impl.h`](../drivers/dsa_vector_impl.h)：

```c
void dsa_vector_config_init(dsa_vector_config_t *config);
uint32_t dsa_vector_capabilities(void);
uint32_t dsa_vector_validate(const dsa_vector_config_t *config);
uint32_t dsa_vector_execute(const dsa_vector_config_t *config);
```

`dsa_vector_validate()` 不访问 MMIO 或张量内存，静态校验张量形状、地址对齐、安全重叠与标量量化参数；`dsa_vector_execute()` 核对硬件能力、写入控制寄存器、发起任务并等待完成。启用 `NMSIS_NN` 与 `DSA_NN_VECTOR_ENABLE` 后，无广播 8 位逐元素加法经 `riscv_add_s8_try_dsa()` 尝试硬件执行，并受运行时开关 `DSA_NN_ACCEL_ADD` 控制。

`CTRL[8]` 选择向量计算引擎，`CTRL[6]` 选择卷积矩阵通路，两者互斥。向量子系统相关寄存器映射如下：

| 字节偏移 | C 标识符 | 用途说明 |
| --- | --- | --- |
| `0x0b0` | `NPU_REG_VECTOR_OP` | 向量操作编码与 16 位数据类型标志 |
| `0x0b4` | `NPU_REG_VECTOR_LENGTH` | 向量元素数量（Softmax 模式下高 16 位为行数、低 16 位为深度） |
| `0x0b8` | `NPU_REG_VECTOR_CAPS` | 能力位图、PE 数量、深度卷积核面积上限与版本号 |
| `0x0bc` | `NPU_REG_VECTOR_CYCLES` | 保留字段，读取返回 0 |
| `0x0c0` | `NPU_REG_VECTOR_COMPUTE` | 保留字段，读取返回 0 |
| `0x0c4` | `NPU_REG_VECTOR_DMA_WAIT` | 保留字段，读取返回 0 |
| `0x0c8` | `NPU_REG_POOL_MAX_TAPS` | 只读池化窗口面积上限，默认 256 |
| `0x0cc` | `NPU_REG_VECTOR_ADD_INPUT1_MULT` | 输入 1 的 Q31 乘数 |
| `0x0d0` | `NPU_REG_VECTOR_ADD_INPUT1_SHIFT` | 输入 1 的移位指数 |
| `0x0d4` | `NPU_REG_VECTOR_ADD_INPUT2_MULT` | 输入 2 的 Q31 乘数 |
| `0x0d8` | `NPU_REG_VECTOR_ADD_INPUT2_SHIFT` | 输入 2 的移位指数 |
| `0x0dc` | `NPU_REG_VECTOR_ADD_LEFT_SHIFT` | 双输入共享左移位数 |

`ADD_S8` 复用公共输入基址、输出基址、零点偏移、输出乘数、输出移位与激活上下限寄存器。`CAPS[6]` 指示 8 位 Softmax 能力，`CAPS[5]` 指示 8 位逐元素加法能力，`CAPS[4]` 指示设备提供 `NPU_REG_POOL_MAX_TAPS` 寄存器，低 4 位指示深度卷积、池化与 8/16 位基础向量能力；`CAPS[15:8]` 为 PE 数量，`CAPS[23:16]` 为深度卷积核面积上限，最高字节为版本号 1。默认顶层的 16 PE、8 PE 与 4 PE 配置分别返回 `0x0131107f`、`0x0131087f` 与 `0x0131047f`。

顶层保留参数 `ENABLE_DW_POOL` 与 `DW_PE_COUNT`，并提供 `ENABLE_VECTOR_ENGINE` 与 `VECTOR_PE_COUNT`。标准处理器配置支持向量计算引擎；未启用该单元的构建在能力寄存器中返回 0，软件在任务启动前自动选择软件实现。

## 验证与完整模型测试

单元级 RTL 测试覆盖通道尾部、不同 PE 数量、3×3 深度卷积、非缓存核形状、填充与步长组合、量化逐元素加法（含 `vector_add_s8_burst` 快速通路与安全重叠边界）、大小窗口池化、非对齐字节地址、跨 4 KiB 突发切分以及总线随机等待。生产 C 驱动与 RTL 协同测试通过 AXI-Lite 提交真实算子任务，并在执行期间屏蔽处理器访问测试张量区域，确保运算完全由硬件完成。

端到端模型测试覆盖 MNIST CNN、MobileNetV1、DS-CNN 与 ResNet-8，软件与硬件对照采用一致的模型权重、输入样本、处理器配置、外部存储时序与编译优化等级，逐层输出均与 RNE 参考张量比对，详细运行步骤见 [完整模型测试](../verif/tflm/model_benchmark/README.md)。
