# 向量计算引擎架构与控制规范

向量计算引擎（Vector Compute Engine，简称 VCE）通过任务描述符与内存映射寄存器（MMIO）接收完整算子任务，在深度可分离卷积（DW）、空间池化、量化逐元素加法、Softmax、基础向量归约与片上零阶优化模式之间复用处理单元（PE）、直接内存访问（DMA）、累加状态与写回接口。完整神经网络处理器（NPU）默认配置 16×16 脉动阵列与 16 个向量处理单元，AXI4 数据总线支持 32 位与 64 位（FPGA 与统一 64 KiB 配置默认采用 64 位）。向量计算引擎与矩阵通路共用 DMA、窗口缓存、`vec_requant` 重量化流水线以及片上统一共享静态随机存取存储器（SRAM）。

## 完整算子支持矩阵

向量计算引擎的主操作码由 `vector_engine_pkg.sv` 中的 4 位枚举类型 `vector_engine_op_t`（对应寄存器 `NPU_REG_VECTOR_OP[3:0]`）定义，数据类型扩展位 `vector_s16`（`NPU_REG_VECTOR_OP[4]`）控制 16 位向量及 16 位空间通路的启用；此外，子系统提供正交的 2 位零阶优化模式输入 `i_zo_vpu_mode`（`2'b01` 对应指数移动平均与范数统计阶段 `zo_ema`，`2'b10` 对应权重更新与随机舍入阶段 `zo_upd`）。

![VCE 算子族总览与硬件数据通路复用](figures/vce_operator_matrix_and_modes.png)

下表基于 [`vector_engine_pkg.sv`](../rtl/npu/vector/vector_engine_pkg.sv)、[`vector_control.sv`](../rtl/npu/vector/vector_control.sv)、[`vector_engine.sv`](../rtl/npu/vector/vector_engine.sv) 与 [`vector_subsystem.sv`](../rtl/npu/vector/vector_subsystem.sv) 列出全部硬件支持的操作码、数据类型、执行子模块、广播与归约能力以及 `vec_requant.sv` 复用方式：

| 操作编码名 | 数值编码 / 模式位 | 输入数据类型 | 输出数据类型 | 执行子模块与内部 PE 操作 | 广播与归约能力 | `vec_requant.sv` 复用或旁路策略 |
| --- | --- | --- | --- | --- | --- | --- |
| `DW_S8`（S8 空间模式） | `op=0`, `s16=0` | S8 输入与权重、S32 偏置、Q31 乘数与移位 | S8 特征图 | `vector_engine` + `vector_pe`（`PE_MADD=0`）+ `vector_shared_store` | 空间窗口 `Kh×Kw` 乘加归约（无通道倍率广播，`depth_multiplier=1`） | 复用 `vec_requant` 窄拉取逐通道通路（`o_dw_quant_req_*` / `i_dw_param_*`），支持 `DW_FINISH` 零气泡折叠，量化结果直出至 `oa_writer` |
| `DW_S8`（S16 空间扩展） | `op=0`, `s16=1`（`TILE=16, PE=8`） | S16 输入、S8 权重、S64 偏置、Q31 乘数与移位 | S16 特征图 | `vector_pe`（`PE_MADD=0`）+ `acc_buf` + `s16_snapshot_store` + `s16_dw_backend` | 空间窗口 `Kh×Kw` 乘加归约，延迟 64 位偏置加法后逐通道出队 | 复用 `vec_requant` 通道 0 标量 64 位宽模式（`i_s16_req_*`），经 `s16_output_dma_bridge` 写回 |
| `AVGPOOL_S8`（S8 空间 / 全局） | `op=1`, `s16=0` | S8 特征图 | S8 特征图 | `vector_engine` + `vector_pe`（`PE_SUM=1`）+ `avg_odd_recip_lut`（128 项）+ `avg_reciprocal` 倒数表 | 空间窗口 `Kh×Kw`（流水直入 `DW_EXECUTE`）或全图线性全局池化求和归约 | 奇数及 2 的幂次分母（2 至 256）走 4 通道倒数乘法快速通路，复用 `vec_requant` 窄拉取通路直出 `oa_writer`（0 额外 DSP、0 额外 BRAM）；其余偶数分母回退通道 0 标量旁路 12 拍 `AVG_WAIT` 路径 |
| `AVGPOOL_S8`（S16 空间扩展） | `op=1`, `s16=1`（`TILE=16, PE=8`） | S16 特征图 | S16 特征图 | `vector_pe`（`PE_SUM=1`）+ `s16_spatial_pool_control` + `s16_avg_pool_pipelined` | 空间窗口 `Kh×Kw` 求和归约（全局池化由 `o_software_fallback` 回退软件） | 旁路 `vec_requant`；2 的幂次分母（`{1,2,4,8,16,32,64,128,256}`）走 3 拍快速移位 RNE 通路，非 2 的幂次分母走 32 拍恢复式位串行除法器，经 `s16_dw_backend` 写回 |
| `MAXPOOL_S8`（S8 空间 / 全局） | `op=2`, `s16=0` | S8 特征图 | S8 特征图 | `vector_engine` + `vector_pe`（`PE_MAX=2`）+ `g_pool_lane_clamp` | 空间窗口 `Kh×Kw` 或全局池化有符号最大值归约 | 旁路 `vec_requant`，逐通道 9 位有符号裁剪后经 `vector_banked_writeback` 写回 |
| `MAXPOOL_S8`（S16 空间扩展） | `op=2`, `s16=1`（`TILE=16, PE=8`） | S16 特征图 | S16 特征图 | `vector_pe`（`PE_MAX=2`）+ `s16_spatial_pool_control` + `s16_pool_shared_finish` | 空间窗口 `Kh×Kw` 有符号最大值归约（全局池化回退软件） | 旁路 `vec_requant`，单级并行钳位后经 `s16_dw_backend` 写回 |
| `MINPOOL_S8` | `op=3`, `s16=0` | S8 特征图 | S8 特征图 | `vector_engine` + `vector_pe`（`PE_MIN=3`）+ `g_pool_lane_clamp` | 空间窗口 `Kh×Kw` 或全局池化有符号最小值归约 | 旁路 `vec_requant`，逐通道 9 位有符号裁剪后经 `vector_banked_writeback` 写回 |
| `VEC_SUM` | `op=4`, `s16=0/1` | S8 或 S16 一维向量 | 单个 S32 标量 | `vector_pe`（`PE_SUM=1`）+ `vector_reduce_alu` | 一维全向量按 `TILE` 分块累加，末段由 `vector_reduce_alu` 串行归约 | 旁路 `vec_requant`，模 `2^32` 累加结果直出至 `vector_banked_writeback` |
| `VEC_MAX` | `op=5`, `s16=0/1` | S8 或 S16 一维向量 | 单个 S32 标量 | `vector_pe`（`PE_MAX=2`）+ `vector_reduce_alu` | 仅对有效元素执行分块与串行有符号最大值归约 | 旁路 `vec_requant`，32 位有符号极值直出至 `vector_banked_writeback` |
| `VEC_MIN` | `op=6`, `s16=0/1` | S8 或 S16 一维向量 | 单个 S32 标量 | `vector_pe`（`PE_MIN=3`）+ `vector_reduce_alu` | 仅对有效元素执行分块与串行有符号最小值归约 | 旁路 `vec_requant`，32 位有符号极值直出至 `vector_banked_writeback` |
| `VEC_DOT` | `op=7`, `s16=0/1` | 两个同类型 S8 或 S16 向量 | 单个 S32 标量 | `vector_pe`（`PE_MADD=0`）+ `vector_reduce_alu` | 双向量逐元素乘加后由 `vector_reduce_alu` 串行归约为单标量 | 旁路 `vec_requant`，模 `2^32` 点积结果直出至 `vector_banked_writeback` |
| `VEC_HADAMARD` | `op=8`, `s16=0/1` | 两个同类型 S8 或 S16 向量 | S32 向量 | `vector_pe`（`PE_MUL=4`） | 无跨元素归约与张量广播，等长逐元素相乘 | 旁路 `vec_requant`，每通道 32 位乘积直出至 `vector_banked_writeback` |
| `ADD_S8`（突发快速通路） | `op=9`, `s16=0`（8B 对齐无重叠） | 两个 S8 向量 | S8 向量 | `vector_add_s8_burst`（64B 双子批次突发） | 无张量广播（等形状展平为一维向量），标量量化参数广播至全部通道 | 复用 `vec_requant` 并行 `i_vec_add_*`（4 通道，3 阶段 `S0/S1/S2`），内部原地回写后单次突发写回 |
| `ADD_S8`（通用 / S16 通路） | `op=9`, `s16=0/1` | 两个 S8 或 S16 向量 | S8 或 S16 向量 | `vector_engine` + `acc_buf` 中间累加 | 无张量广播，支持安全重叠（含原位）；标量量化参数广播至全部通道 | 复用 `vec_requant` 并行 `i_vec_add_*`（`p_add_lanes` 通道，`S0/S1/S2` 分步），经 `vector_banked_writeback` 写回 |
| `SOFTMAX_S8` | `op=10`, `s16=0` | S8 向量 + Q31 指数查找表 | S8 向量 | `vector_softmax` + `vector_softmax_accumulator`（复用 `acc_buf`） | 单行内沿深度维（`depth <= TILE`）执行最大值与指数和归约 | 复用 `vec_requant` 通道 0 标量旁路乘法器（3 拍延迟）完成牛顿-拉夫逊倒数迭代与输出缩放，经 `vector_banked_writeback` 写回 |
| `ZO_EMA`（零阶优化阶段 1） | `i_zo_vpu_mode=2'b01` | S16 历史 EMA、S8 扰动方向与梯度缩放因子 | S16 更新后 EMA + 全局 `zo_clz_k` | `vector_engine` 内置 EMA/RWH 逻辑 + 2 级 `zo_l1_abs_acc_q` + `zo_clz24` | 全张量 L1 绝对值之和归约并计算 24 位前导零移位量 | 旁路 `vec_requant`，16 位更新结果经 `vector_banked_writeback` 原位写回 |
| `ZO_UPD`（零阶优化阶段 2） | `i_zo_vpu_mode=2'b10` | S16 EMA + S8 权重 + 随机舍入种子 | S8 更新后权重（`[-127, 127]`） | `vector_engine` 零阶更新状态机 | 无归约，全局 `o_zo_clz_k + 8` 移位量与步长参数广播至全部权重 | 复用 `vec_requant` 通道 0 标量旁路（含随机舍入 `i_zo_sr_en` 与钳位），经 `vector_banked_writeback` 原位写回 |

图像张量采用 NHWC 内存布局，深度卷积权重采用 `[Kh, Kw, C]` 布局。单条图像命令处理一个批次，NMSIS 驱动按批次顺序提交多批次任务。等形状逐元素加法将连续张量展平为一维向量并保持原始元素顺序，广播加法由 TFLM 通用软件内核执行。`VEC_SUM` 与 `VEC_DOT` 的 32 位累加结果按 `2^32` 取模，`VEC_MAX` 与 `VEC_MIN` 执行有符号比较。

软件接口定义的深度卷积核面积上限为 `DSA_DW_MAX_TAPS = 49`，池化窗口面积上限为 `DSA_POOL_MAX_TAPS = 256`。默认硬件 `POOL_MAX_TAPS = 256` 可覆盖 DS-CNN 的 25×5 平均池化、ResNet-8 的 8×8 平均池化及 16×16 窗口。驱动在提交前同时检查软件上限与设备公布的能力寄存器：当 `CAPS[4]` 置位时从 `NPU_REG_POOL_MAX_TAPS` 读取池化窗口上限，否则读取 `CAPS[23:16]`。池化算子要求输入输出零点均为 0、膨胀系数为 1，且每个输出窗口至少包含 1 个有效输入元素。

## 16-PE 数据流与三大执行通路复用机制

向量计算引擎在 [`vector_engine.sv`](../rtl/npu/vector/vector_engine.sv) 中围绕 `TILE = 16` 的通道段粒度构建单套前端操作数缓冲与累加寄存器堆，并按算子类型与精度模式分派至三大执行通路：`vector_datapath.sv`（S8 通用向量、S8 DW、S8 池化、Softmax 与零阶模式）、`s16_dw_datapath.sv`（16 位空间深度卷积）与 `s16_spatial_pool.sv`（16 位空间平均/最大池化）。

![16-PE VCE 向量引擎微架构与多算子数据流](figures/vce_16pe_dataflow_detail.png)

### 16-PE 前端取数、地址生成与寄存器复用

前端由 [`vector_address.sv`](../rtl/npu/vector/vector_address.sv) 与 [`vector_operand_store.sv`](../rtl/npu/vector/vector_operand_store.sv) 协同驱动，为处理单元阵列提供无气泡数据供给：

1. **多模式地址生成（`vector_address.sv`）**：模块按算子类型切换三套地址推进逻辑。空间模式下按输出通道段 `channel_base`（步长 `TILE`）与空间坐标 `(oy, ox)` 向共享窗口队列发起 `(p0, q0, cols)` 描述符，同时按二维行步长 `input_c` 一次 DMA 读取当前通道段的全部 `Kh × Kw` 深度卷积权重（以及等距递增的偏置、乘数、移位数组）；全局池化模式（1×1 输出、窗口覆盖整图、无填充、膨胀为 1）切换为像素线性突发分批读取（每批最多 `2 * TILE` 个元素）；一维向量模式（`VEC_*`、`ADD_S8/S16`、`SOFTMAX_S8`、`ZO_*`）按 `TILE` 元素步长连续递增左/右操作数基址。
2. **四组预取缓冲与局部通道选通（`vector_operand_store.sv`）**：当 `p_pe_count >= 16` 时，输入暂存深度扩展为 `4 * TILE = 64` 个 16 位有符号槽位（对应 4 个独立预取通道段槽，小于 16 PE 时为 `2 * TILE = 32` 槽位），配合窗口队列的 2 位 `rsp_tag` 实现最多 4 个卷积核位置或像素的流水预取。读取侧采用 `g_aligned_lanes_pe16` 分层多路结构：4 行直接读取后仅对通道 0 至 7 保留四分之一与半宽度局部选通，消除传统 16 路全交叉开关的面积与扇出开销。
3. **16×32 位 `acc_buf` 跨算子复用**：引擎内部维护 16 项 32 位寄存器 `acc_buf[TILE]`，在不同模式下承担五种职责：
   - 深度卷积与池化模式：保存当前输出像素 16 个通道的 32 位累加部分和（PS）或极值；
   - 一维归约模式（`VEC_SUM/MAX/MIN/DOT`）：保存跨块并行局部归约结果，并在末块结束后逐通道送入 `vector_reduce_alu`；
   - 通用 `ADD_S8/S16` 模式：保存 `S0` 与 `S1` 阶段输入重量化后的 32 位中间和，再送入 `S2` 输出重量化；
   - `SOFTMAX_S8` 模式：兼作 16×32 位指数结果缓存（`vector_softmax_accumulator` 复用接口），省去独立 512 个触发器的指数暂存阵列；
   - 16 位空间扩展模式（`s16_dw_active` 与 `s16_pool_active`）：直接承接 8 个 `vector_pe` 分两拍（低 8 通道与高 8 通道）产出的 32 位累加结果。

### 通路一：通用 16-PE 计算与 Softmax 通路（`vector_datapath.sv`）

[`vector_datapath.sv`](../rtl/npu/vector/vector_datapath.sv) 实例化 `PE_COUNT`（完整 NPU 默认 16）个 `vector_pe`、1 个 `vector_softmax_accumulator` 与 1 个 `vector_softmax`。

- **`vector_pe` 硬件微架构与同通道前递**：每个 `vector_pe` 在 `i_en` 有效时单拍锁存操作数 `a`、`b`、`acc` 与 3 位内部操作码 `pe_op`（`PE_MADD=0`、`PE_SUM=1`、`PE_MAX=2`、`PE_MIN=3`、`PE_MUL=4`；由于 `ENABLE_EXTENDED_MULTIPLY=1'b0`，扩展乘法 `PE_MUL_UU=5` 与 `PE_MUL_SU=6` 静态输出 0）。`PE_SUM` 自动将乘数 `b` 钳位为 `16'sd1`，`PE_MUL` 自动将累加输入 `acc` 清零，统一复用同一组 16×16→32 位有符号乘加器（`mac_value[31:0]`）；`PE_MAX` 与 `PE_MIN` 通过高位相等判定 `acc_high_equal` 与 17 位低位差值 `low_difference` 实现 32 位有符号极值比较。针对深度卷积与流水化 S8 空间池化中相邻卷积核位置连续访问同一通道组的数据冒险，引擎在输入端建立直通前递通路：当 `(depthwise || (spatial && !c.vector_s16)) && !dw_finish_pending_q && dw_commit_vld && (dw_commit_index == compute_index)` 成立时，硬件直接将本拍 `pe_result[lane]` 旁路回送至 `vector_pe` 的 `acc` 输入，维持背靠背满吞吐执行。
- **S8 池化后处理与 4 通道倒数乘法加速**：S8 `MAXPOOL_S8` 与 `MINPOOL_S8` 在 PE 累加完成后直接经每通道 9 位有符号裁剪逻辑 `g_pool_lane_clamp` 输出至 `vector_banked_writeback`，完全旁路 `vec_requant`。S8 `AVGPOOL_S8` 在 Phase 1-B 中优先走 4 通道倒数乘法快速通路（复用 `vec_requant` 窄拉取通路直出 `oa_writer`），覆盖全部奇数分母（1 至 255）及 2 的幂次分母（2 至 256）；仅在非 2 的幂次偶数分母时回退 `vec_requant` 通道 0 标量旁路的 12 拍 `AVG_WAIT` 倒数与余数修正路径。
- **`vector_softmax` 定点流水**：Softmax 复用 `acc_buf` 暂存最多 16 个 Q31 指数值并由 `vector_softmax_accumulator`（Xilinx 7 系列 FPGA 映射为单颗 `DSP48E1`）完成求和；随后 `vector_softmax`（配置 `MULTIPLIER_LATENCY = 3`）复用 `vec_requant` 通道 0 标量乘法器执行 3 轮牛顿-拉夫逊 Q31 倒数迭代（`RECIP_INIT` → `RECIP_ERROR` → `RECIP_UPDATE`），最终通过固定 48 位预移位加 18 位桶形移位器归并保护位与粘滞位，完成精确 RNE 舍入。

### 通路二：16 位空间深度卷积通路（`s16_dw_datapath.sv`）

当配置满足 `TILE == 16 && PE_COUNT == 8 && cfg.vector_s16 && (cfg.op == DW_S8)` 时，硬件激活 `s16_dw_active`，进入 [`s16_dw_datapath.sv`](../rtl/npu/vector/s16_dw_datapath.sv) 定义的延迟偏置硬件复用架构：

- **默认延迟偏置复用（`p_defer_bias_add = 1`）**：在 `p_enable_s16_spatial = 1` 的默认配置下，硬件不再例化独立的 64 位分组累加器 `s16_dw_vector_accum_grouped`（节省 8 颗 DSP48E1、1,728 个触发器与 16 个 64 位加法器），而是直接复用通用通路中的 8 个 `vector_pe`（分两拍覆盖 16 通道）与 16×32 位 `acc_buf`。为保证 32 位累加过程中的算术安全性，硬件通过 `s16_pe_acc_sign_q` 与 `s16_pe_prod_sign_q` 实时监视有符号 32 位溢出状态。
- **32 位轻量快照与出口 64 位偏置注入**：单像素全部 `Kh × Kw` 卷积核位置累加完成后，结果转存至 `s16_snapshot_store` 的 16×32 位快照阵列 `snapshot_buf_32_q`（相较 64 位快照再省 512 个触发器）。随后在 [`vector_subsystem.sv`](../rtl/npu/vector/vector_subsystem.sv) 的单通道出口寄存器 `s16_qreq_*_q` 处，由 `s16_bias_loader`（跨通道共享单个清零/数据选择多路器 `shared_wr_data64`）读出当前通道对应的 64 位偏置并与符号扩展后的 32 位累加值相加，将完整的 64 位和连同 `s16_shared_nmsis_param_path` 提供的逐通道 `(multiplier, shift)` 送入 `vec_requant` 通道 0 的 64 位宽模式接口（`o_s16_quant_req_*`）。
- **后端打包与写回共享（`s16_dw_backend`）**：`vec_requant` 返回的 16 位饱和结果经 `s16_output_packer` 打包并通过 `s16_output_dma_bridge` 写入主存或片上共享暂存区。`s16_dw_backend` 内部通过标志 `bridge_owner_pool` 在 16 位深度卷积与 16 位空间池化之间互斥复用同一套打包器与写回桥，并在 `vector_subsystem` 顶层按 `s16_any` 与 S8 `vector_banked_writeback` 共享同一条 DMA 写通道。

### 通路三：16 位空间池化通路（`s16_spatial_pool.sv`）

当配置满足 `TILE == 16 && PE_COUNT == 8 && cfg.vector_s16 && (cfg.op == AVGPOOL_S8 || cfg.op == MAXPOOL_S8)` 且非全局池化模式时，硬件激活 `s16_pool_active`（16 位全局池化通过 `o_software_fallback` 交由软件执行）：

- **窗口累加复用与后处理串行化**：窗口内 16 通道的求和或最大值扫描完全复用 `vector_pe` 与 `acc_buf`。完成单像素窗口扫描后，`s16_spatial_pool_control` 依次按 `o_acc_read_index` 从 `acc_buf` 读出各有效通道的 32 位结果，送入 `s16_pool_shared_finish`（`vector_engine` 中配置单除法器 `p_dividers = 1`）。
- **2 的幂次分母 3 拍快速通路与 32 拍恢复式除法器**：在 `s16_avg_pool_pipelined` 中，模块在 `IDLE` 拍直接判定有效窗口点数 `i_count` 是否属于 `{1, 2, 4, 8, 16, 32, 64, 128, 256}`（信号 `pow2_divisor_in`）。命中时，`IDLE` 拍组合计算右移商 `pow2_quotient_in` 与精确 RNE 舍入进位 `pow2_inc_in`，并跳过 32 拍 `DIVIDE` 与 `DECIDE` 状态直接转入 `SIGN` → `CLAMP`（仅需 3 拍即输出单通道结果）；仅对非 2 的幂次分母执行 `IDLE → DIVIDE（32 拍）→ DECIDE → SIGN → CLAMP`。在 `CLAMP` 阶段，下界比较 `avg_lt_min`、上界比较 `avg_gt_max` 与区间反转检查 `avg_min_gt` 并行展开；对于 16 位 `MAXPOOL_S8`，`s16_pool_shared_finish` 同样经单级并行比较（`max_lt_min`、`max_gt_max`、`min_gt_max`）直接输出。综合阶段（`SYNTHESIS` 宏定义下），仅用于仿真的覆盖率监控器 `s16_prefetch_coverage` 与 `s16_window_coverage` 被自动旁路，节省 384 个触发器。

## Phase 1-B 流水化增强与面积时序瘦身机制

在 Phase 1-B（提交 `dffeb204`）与面积时序瘦身（提交 `1bcdedd8`）中，向量计算引擎在保持全部算子 0-LSB 精度的前提下，针对控制气泡、池化吞吐、逻辑级数与异步复位扇出完成了系统性重构。

![VCE Phase 1-B 流水化增强与面积时序瘦身结构](figures/vce_phase1b_pool_dw_pipeline.png)

### `DW_FINISH` 零气泡折叠与 S8 池化流水化

1. **`DW_FINISH` 状态折叠（`dw_s8_fold_fire`）**：在原有状态机中，S8 深度卷积每完成一个输出像素的末抽头计算后，必须先跳转到 `DW_FINISH` 停顿 1 拍触发快照写入，再回到 `DW_EXECUTE` 执行下一像素的抽头 0。Phase 1-B 在 `vector_engine_control` 中引入 `dw_s8_fold_fire` 信号：当满足 `!c.vector_s16 && (depthwise || pool_tap_fast_ok) && dw_tap_advance && tap_last_modulo && position_has_more && !tap_last_zero` 时，控制状态机在末抽头提交拍直接停留在 `DW_EXECUTE`，同步递增输出坐标 `(ox, oy)` 并重置抽头计数，同时在 `vector_engine` 中置位 `dw_finish_pending_q` 并锁存上一像素的写回地址 `dw_finish_addr_q` 与有效点数 `dw_finish_taps_q`。下一拍前台零气泡启动新像素抽头 0 累加，后台同拍触发 `dw_snapshot_fire` 将上一像素结果写入共享 PS SRAM。仅当上一快照尚未排空（`dw_fold_stall = dw_finish_pending_q && dw_snapshot_vld`）时自动插入停顿。
2. **S8 空间池化与全局池化流水化**：对于 S8 空间池化（`pool_win_pipe = spatial && !depthwise && !global_pool && !c.vector_s16`），状态机从 `OUTPUT_INIT` 直接进入 `DW_EXECUTE` 流水扫描窗口并复用 `dw_s8_fold_fire`；对于 S8 全局池化（`global_pool_pipe = global_pool && !c.vector_s16`），状态机在 `EXECUTE` 内部连续遍历通道组与像素批次（`pool_pixel_has_more_live`），消除每拍往返 `EXECUTE_COMMIT` 的控制气泡。
3. **4 通道倒数乘法 AvgPool（0 额外 DSP、0 额外 BRAM）**：在 `vector_control.sv` 中，硬件通过 `is_fast_avg_taps` 判定有效窗点数 `valid_taps` 是否为奇数（`v[0] == 1`）或 2 的幂次（`{2, 4, 8, 16, 32, 64, 128, 256}`）。命中快速条件时，`vector_engine.sv` 通过 128 项静态常量查找表 `avg_odd_recip_lut(N[7:1])` 获取奇数分母的 Q30/Q31 向上取整倒数 $M = \lceil 2^S / N \rceil$（2 的幂次分母直接取 `32'sh40000000`），并经 `taps_floor_log2` 计算右移位宽 $S = 30 + \lfloor \log_2(N) \rfloor$。锁存至 `dw_snapshot_pool_mult_q` 与 `dw_snapshot_pool_shift_q` 后，16 通道窗口和经与 `DW_CONV_2D` 相同的双槽快照通路送入 `vec_requant` 4 通道乘法器并行完成定点乘法、RNE 舍入与激活钳位，16 通道仅需 4 拍发射，不增加任何 DSP48E1 与 BRAM，且对全部奇数及 2 的幂次窗口保持 0-LSB 精确一致。

![VCE Phase 1-B DW_FINISH 零气泡折叠与 S16 AvgPool 快速通路时序](figures/timing_vce_dw_fold_pool.png)

### `vector_control.sv` 与 `vector_operand_store.sv` 面积时序瘦身实测数据

下表汇总提交 `1bcdedd8` 在 Xilinx Artix-7 综合审计中对两个高扇出子模块的实测瘦身效果：

| 模块文件 | 指标 | 瘦身前 | 瘦身后 | 变化幅度 | 主要电路重构机理 |
| --- | --- | ---: | ---: | ---: | --- |
| `vector_control.sv` | LUT 数量 | 1,459 | 1,111 | -23.9% | 坐标由 34 位收窄至 18 位有符号整数；`next_state` 与 16 个预译码状态标志解耦（消除 55 路译码锥）；跨状态共享位置/核步进增量器 |
| `vector_control.sv` | FDCE 数量 | 1,722 | 66 | -96.2% | 仅对状态机、加载类型与缓冲槽位保留异步复位；配置载荷、坐标与数据计数器全部迁移至无异步复位 `always_ff @(posedge clk)`（映射为 FDRE） |
| `vector_control.sv` | 最大逻辑级数 `max_lvl` | 13 | 12 | -1 级 | 预寄存 `active_m1_q`、`active_mpe_q`、`active_gt_pe_q` 替代 5 位 `<` 比较器；`vector_config_check` 复用单 16×16 乘法器并以 `32+1` 位溢出标志取代 3 组 64 位寄存器 |
| `vector_operand_store.sv` | LUT 数量 | 3,694 | 3,430 | -7.1% | `bias_buf` 改用直接寄存器映射替代 16 个深度 1 `regfile`；预合并全局标量与初始化写源，将 8 路 5:1 多路器压缩为 1 级标量预选 + 8 路 3:1 多路器 |
| `vector_operand_store.sv` | MUXF 原语数 | 447 | 278 | -37.8% | `p_input_bank_storage == 1` 时将 `input_bank_contents` 恒置 0 以确保 `mem` 映射为分布式 RAM 而非 FF+MUXF；共享 ZO_EMA 与 Softmax 标量写地址比较器 |
| `vector_operand_store.sv` | 最大逻辑级数 `max_lvl` | 4 | 3 | -1 级 | 直接在行空间计算分布式 RAM 读行号 `input_bank_read_row`（`rd_compute_row`/`rd_spatial_row`/`rd_pool_row`/`rd_scalar_row`），缩短 `active` 至 `RAMD32/ADDRA` 路径 |

## 典型算子数据流与数值演算示例

### 示例一：MobileNetV1 3×3 深度卷积（`DWConv3x3`）数据流与数值演算

以 MobileNetV1 第一层深度卷积（`DWConv3x3`，步长 `stride = 1`，填充 `pad = 1`，通道数 $C = 32$）为例，向量计算引擎将其切分为 2 个 16 通道段（`channel_base = 0, 16`）。在首个通道段中：

1. **权重与参数预装载**：`vector_address` 经二维 DMA 一次读取 9 个抽头 × 16 通道的 INT8 权重（144 字节）至 `vector_shared_store` 输入激活区底部，随后读取 16 项 INT32 偏置至 `bias_buf`、16 项逐通道 Q31 乘数与移位量至 `vector_operand_store`。
2. **背靠背乘加与 `DW_FINISH` 零气泡折叠**：以输出像素 `(oy=1, ox=1)` 的通道 0 为例，3×3 窗口内 9 个抽头均落在特征图边界内（`dw_in_bounds = 1`）。16 通道由 8 个 `vector_pe` 分 2 拍（`compute_index = 0, 8`）完成每个抽头累加（16 PE 配置下单拍完成）。在第 9 个抽头（`tap = 8`，`tap_last_modulo = 1`）的最后通道组提交拍，`dw_s8_fold_fire` 置高，状态保持 `DW_EXECUTE` 并立即推进至像素 `(oy=1, ox=2)` 的抽头 0；下一拍 `dw_snapshot_fire` 将像素 `(oy=1, ox=1)` 的 16 通道 INT32 累加值写入共享 PS SRAM，并触发 `o_dw_quant_req_valid` 交由 `vec_requant` 4 通道流水线完成重量化与 `oa_writer` 写回。
3. **单通道逐步数值演算**：设像素 `(1, 1)` 通道 0 的 3×3 输入窗口像素（已减输入零点 `-128`，等价于 $x_i + 128$）与权重对应乘积之和为 `12,480`，通道 0 偏置 `bias[0] = -480`，逐通道量化参数为 `multiplier = 0x4CCD_CCCD`（$1{,}288{,}490{,}189 \approx 0.6 \times 2^{31}$），`shift = -8`（`right_shift = 39`），输出零点 `output_offset = -128`，激活范围为 `[-128, 127]`：
   - 累加和与偏置：`acc = 12,480 + (-480) = 12,000`。
   - Q31 定点乘法：$P = 12{,}000 \times 1{,}288{,}490{,}189 = 15{,}461{,}882{,}268{,}000$。
   - 右移 39 位与 RNE 舍入：$P / 2^{39} = 28.125$，商 $q = 28$，小数部分 `0.125 < 0.5`，舍入增量 `inc = 0`。
   - 零点偏移与钳位：`y = clamp(28 + (-128) + 0, -128, 127) = -100`（`0x9C`）。

### 示例二：平均池化（`AvgPool`）4 通道倒数乘法与 S16 快速通路数值演算

1. **S8 3×3 空间平均池化（奇数窗口 $N = 9$，4 通道倒数乘法快速通路）**：
   - `valid_taps = 9` 为奇数，`is_fast_avg_taps` 返回 `1`。硬件查表 `avg_odd_recip_lut(9 >> 1 = 4)` 得 `mult = 32'sh38E3_8E39`（$954{,}437{,}177$），经 `taps_floor_log2(9) = 3` 得右移位宽 `shift = 30 + 3 = 33`。
   - 设某通道 9 个 S8 像素累加和为 `sum = 221`（实数均值 $221 / 9 = 24.5556$），激活范围为 `[-128, 127]`。
   - `vec_requant` 计算 $P = 221 \times 954{,}437{,}177 = 210{,}930{,}616{,}117$；右移 33 位得 $210{,}930{,}616{,}117 / 2^{33} \approx 24.55555556$，保护位为 `1`、粘滞位为 `1`，RNE 进位 `inc = 1`，最终输出 `24 + 1 = 25`，与精确整数除法 `RNE(221 / 9) = 25` 实现 0-LSB 对齐。
2. **S16 2×2 空间平均池化（2 的幂次窗口 $N = 4$，`s16_avg_pool_pipelined` 3 拍快速通路）**：
   - `i_count = 4` 命中 `pow2_divisor_in`（移位量 `k = 2`）。设某通道 S16 窗口累加和 `i_sum = -1026`（绝对值 `1026`，二进制末两位 `10`，即余数 `2 = 4/2` 恰好位于中点）。
   - `IDLE` 拍直接求商 `pow2_quotient_in = 1026 >> 2 = 256`（偶数，`lsb = 0`），因余数恰为中点且商为偶数，RNE 进位 `pow2_inc_in = 0`，直接跳过 32 拍 `DIVIDE` 进入 `SIGN` 拍恢复符号为 `-256`，第 3 拍 `CLAMP` 完成上下界比较并输出 `-256`。

## 与 `vec_requant.sv` 的四路互斥交互与反压机制

[`vec_requant.sv`](../rtl/npu/writeback/requant/vec_requant.sv) 采用主动窄拉取（Fetch）与 7 级固定延迟流水线（`REQUANT_LATENCY = 7`）架构，将计算阵列宽度 `VLEN = 16` 与内部量化并行度 `p_compute_lanes`（默认 4 通道，可配 8 通道）解耦。向量子系统通过四组互斥接口复用该模块的硬件乘加与移位舍入资源，避免在 VCE 内部重复例化高面积量化流水线。

![量化数据通路与矩阵引擎及 VCE 交互微架构](figures/requant_matrix_vce_interaction.png)

### 四路复用协议与数据通路

1. **S8 深度卷积与 4 通道倒数 AvgPool 共享窄拉取通道（`o_dw_quant_req_*` / `i_dw_param_*`）**：
   - `vector_engine` 在单像素 16 通道累加完成后，先将 16×32 位部分和快照写入统一共享存储的部分和区逻辑行（`o_ps_write_en`），随后占用两个结果槽位之一（`dw_result_reserved[1:0]`，由 `dw_quant_next_slot` 轮转分配），并将该通道段的逐通道 `(multiplier, right_shift)`（AvgPool 模式下广播 `dw_snapshot_pool_mult_q` 与 `dw_snapshot_pool_shift_q`）经 `i_dw_param_we` 写入 `vec_requant` 内部的逐通道参数表（槽位 0 复用矩阵通道空闲的 `ws_mul_q` / `ws_amt_q`，槽位 1 使用专用 `dw_mul_slot1_q` / `dw_amt_slot1_q`）。
   - `vec_requant` 接收到 `o_dw_quant_req_valid` 后，自动从 `ps_result_ring_bridge` 按每拍 `p_compute_lanes` 个通道主动拉取部分和（`o_fetch_req`、`o_fetch_batch_sel`），送入 7 级 `requant_compute_lane` 流水线完成 Q31 乘法、RNE 移位、输出零点叠加与 S8 钳位，结果直接推送至 `requant_to_oa_packer` → `oa_writer` 写回内存（完全旁路 `vector_banked_writeback`），并在末拍完成后回传 `quant_rsp_valid` 与 `quant_rsp_tag` 释放对应的 `dw_result_reserved` 槽位。
2. **并行逐元素加法通道（`i_vec_add_*`）**：
   - 激活 `i_vec_add_en` 时，`vec_requant` 强制开启全部 `p_compute_lanes` 条计算通道（`lane_en_eff = 1`）并抑制主窄拉取输出 `o_out_valid`，以固定节拍提供并行 Q31 乘加与 RNE 舍入。
   - 在 `vector_subsystem` 中，`vector_add_s8_burst` 与通用 `vector_engine` 通过 `add_burst_active_q` 互斥驱动该组端口：两者均在出口处加装 1 拍边界寄存器（`vec_add_*_q`），第 7 拍采样 32 位舍入结果 `i_vec_add_rounded`，第 8 拍采样裁剪后的 8 位输出 `i_vec_add_s8`。通用 `vector_engine` 内部按 `add_vec_step` 状态表顺序发射 `S0`（+7 拍回写 `acc_buf`）、`S1`（`+ADD_GROUPS` 发射、`+7+ADD_GROUPS` 与 `acc_buf` 累加）与 `S2`（`+8+ADD_GROUPS` 发射、`+16+ADD_GROUPS` 写回输出）；`vector_add_s8_burst` 则以 2 个子批次交错发射并配合第 6 拍预读寄存器 `acc_wb_rd_q` 维持满带宽流水。
3. **S16 深度卷积标量 64 位宽模式通道（`i_s16_req_*` / `o_s16_rsp_*`）**：
   - 仅在 `p_enable_wide = 1` 时启用，独占通道 0，接收 64 位累加和与逐通道 Q31 乘数/移位参数，返回 16 位裁剪输出与请求标签。
4. **通道 0 标量旁路通道（`i_vec_scalar_*` / `o_vec_scalar_*`）**：
   - 仅在 `p_enable_scalar_bypass = 1` 时启用，强行置位 `lane0_en = 1` 并屏蔽通道 0 主流输入 `lane_i_valid = 0`，互斥服务于三类算子：S8 `AVGPOOL_S8` 非快速偶数分母回退路径（32×32→64 位乘法）、`SOFTMAX_S8`（3 拍固定延迟 32×32→64 位乘法）以及零阶更新 `zo_upd`（乘加、按 `o_zo_clz_k + 8` 右移、随机舍入 `i_zo_sr_en` 与 `[-127, 127]` 钳位）。

### 多级反压传播与防死锁机制

不同复用模式在 `vec_requant.sv` 中对应差异化的流控与反压传播路径：

- **S8 深度卷积与 4 通道 AvgPool 窄拉取反压**：`vec_requant` 内部定义全局流水推进信号 `pipe_advance = !o_out_valid || i_out_ready`。当下游 `requant_to_oa_packer` 或 `oa_writer` 拉低 `i_out_ready` 时，`pipe_advance` 清零并冻结 7 级计算流水线；同时输入端的两项寄存滑窗缓冲（`in_buf_*_q` 与 `skid_*_q`）吸收当前已在途的 `ps_result_ring_bridge` 读响应，一旦 `skid_valid_q` 置位立即拉低 `o_fetch_req` 停止新拉取。上游 `vector_engine` 在 `dw_snapshot_vld == 1` 或双结果槽位 `dw_result_reserved[1:0]` 均被占用时暂停下一像素的快照提交，并在共享存储读响应提前到达且非末次发射（`i_ps_read_valid && !dw_quant_last_issue`）时自动重挂 `read_pending`，防止双槽交错下的响应丢失。
- **S16 深度卷积标量宽模式反压**：通道 0 内部通过 `s16_step = !s16_response_q || i_s16_rsp_ready` 实现独立冻结；当 `s16_output_dma_bridge` 写回受阻导致 `i_s16_rsp_ready = 0` 时，通道 0 暂停推进。入口握手 `o_s16_req_ready` 同时校验 32 位在途标签位图 `s16_tags_q[31:0]` 的唯一性与主窄拉取流水的空闲标志 `!pipe_busy`，避免资源冲突与标签覆写。
- **并行加法与标量旁路开环无停顿调度**：`i_vec_add_*` 与 `i_vec_scalar_*` 均采用固定延迟开环流水，不接收下游 `ready` 反压；发送方（`vector_add_s8_burst` 或 `vector_engine`）在发射前确保片内接收缓冲或累加寄存器空余，保证每一拍发射在固定延迟后必定被消费，从而切断跨模块组合反压环路。

## 零先写后读冲突地址重叠判定与错误拦截机制

为配合 64 KiB 片上共享暂存区实现跨层无搬移张量复用，[`vector_control.sv`](../rtl/npu/vector/vector_control.sv) 中的 `vector_config_check` 模块在 `RANGE_COMPARE` 阶段对源操作数与目的输出地址区间实施零先写后读冲突（Zero-WAR）安全重叠判定，并对非法重叠或配置错误通过 `err = 2'b01` 实施执行前硬拦截。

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

主控制器 `vector_engine_control` 在 `CHECK_WAIT` 状态检测到 `config_check_done && config_check_error` 后，在组合逻辑 `error_local` 中将任务错误码置为 `2'b01`（配置错误），直接跳过后续 DMA 装载与计算状态进入结束响应，不向片上共享暂存区或外部主存发起任何读写事务。平均池化在 `QUANT_INIT` 阶段若检测到某输出窗口有效元素数 `valid_taps == 0` 同样上报 `2'b01`；而运行期 DMA 读/写错误、窗口响应故障、共享存储冲突错误与 S16 后端故障则经由 `vector_engine_error_select` 的 `i_override` 通道以高优先级上报 `2'b10`（运行期错误）。

## 逐元素加法突发快速通路与子系统存储协作

对于未与前级卷积融合的独立逐元素 8 位加法层（例如残差网络分支汇聚），[`vector_subsystem.sv`](../rtl/npu/vector/vector_subsystem.sv) 在通用 `vector_engine` 旁并联了专用突发单元 `vector_add_s8_burst`，直接复用 `vec_requant` 的并行量化流水线执行高吞吐向量加法。

### `vector_add_s8_burst` 架构演进与当前实现

该突发快速通路初版按 128 字节（16 拍 64 位 AXI4 突发，对应 32 组 × 4 通道）组织片内输入与累加缓冲；随后在面向 ASIC 面积与 Artix-7 FPGA 组合逻辑级数（目标不超过 13 级）的协同优化中，收敛为当前 RTL 中的 **64 字节（`CHUNK_BEATS = 8`，即 8 拍 64 位数据）双子批次交错突发结构**，并在提交 `c1a7397f` 中进一步将 `buf_acc[0:SUB_GROUPS-1]` 展平为一维 `p_add_lanes * 32` 位宽数组映射至 `RAM32M`、由 `ST_WR_DATA` 与 `ST_RUN` 共享单个 `buf_a_raddr` 读端口，同时将 `vec_add_offset_q` 收窄为 8 位有符号整数：

- **准入判定与寄存器切分（`add_burst_eligible_q`）**：`vector_subsystem` 在任务启动前对当前 MMIO 配置逐拍寄存准入标志 `add_burst_eligible_q`，切断启动组合级联。进入快速通路须同时满足：`p_bus_width == 64`、`p_add_lanes == 4`、非零阶模式（`i_zo_vpu_mode == 2'b00`）、8 位 `ADD_S8` 算子、`input_base` / `rhs_base` / `output_base` 三基址 8 字节对齐、向量长度 8 字节对齐且处于 `[16 B, 16 MiB)` 范围内、高位地址不溢出（`addb_no_ovf`）、满足 21 位紧凑无重叠判据（`addb_no_olp`，确保目的区间与两个输入区间互不相交）以及全部标量量化参数合法（`addb_params_ok`）。不满足准入条件的 `ADD_S8` 任务（含允许安全重叠的原位/滑动加法与非对齐任务）自动透传至通用 `vector_engine` 执行。
- **4 KiB 边界自适应裁剪**：状态 `ST_PREP` 依据 `cur_a_q`、`cur_b_q` 与 `cur_o_q` 的低 12 位计算各通道距 4 KiB 页边界的剩余拍数，与剩余总拍数 `rem_beats_q` 取最小值作为本次突发拍数 `n_beats_c`（1 至 8 拍），确保单次 AXI4 读/写突发均不跨越 4 KiB 边界。
- **紧凑缓冲与预读流水**：状态机依次经 `ST_RD_A_REQ / ST_RD_A_WT` 与 `ST_RD_B_REQ / ST_RD_B_WT` 读入最多 8 拍（64 字节）操作数至 `buf_a_lo/hi` 与 `buf_b_lo/hi`，随后在 `ST_RUN` 中将最多 16 组（每组 4 通道）拆分为 2 个子批次（`sb_q = 0..1`，每子批次 `SUB_GROUPS = 8` 组），按 `phase_q = 0`（输入 1 重量化 `S0`）、`1`（输入 2 重量化 `S1`）、`2`（和值输出重量化 `S2`）顺序无气泡交错发射。模块仅保留 8 项 4 通道 32 位累加缓冲 `buf_acc`，并在跟踪移位寄存器第 6 拍提前将 `buf_acc[pipe_slot_q[5]]` 预读至寄存器 `acc_wb_rd_q`，将 8:1 读多路选择与 32 位加法器分隔至相邻时钟周期；最终 `S2` 阶段的 8 位输出原地写回 `buf_a_lo/hi`，经 `ST_WR_REQ / ST_WR_DATA / ST_WR_WT` 单次突发写回内存。

### 与 `vector_shared_store.sv` 的存储协作

完整 NPU 在 `SHARED_RAM_ENABLED = 1` 时向向量子系统传入 `p_shared_storage_enable = 1`，通过 [`vector_shared_store.sv`](../rtl/npu/buffers/vector_shared_store.sv) 将向量逻辑存储访问映射至统一 64 KiB 共享静态随机存取存储器，不增加独立片上存储实例。`vector_add_s8_burst` 使用片内紧凑寄存器缓冲 `buf_a / buf_b / buf_acc`，执行期间不占用 `vector_shared_store` 端口；深度卷积与空间算子则通过 `vector_shared_store` 共享底层存储体：

| 数据对象 | 默认尺寸 | 共享配置中的位置 | 生命周期与访问方式 |
| --- | ---: | --- | --- |
| 当前通道段的深度卷积权重 | `49 × 16 × 8 bit = 784 B` | 底部输入激活（IA）区，经 IA 端口 0 访问 | 每通道段装载一次，供该通道段全部输出像素复用 |
| 量化前 32 位部分和结果 | `16 × 32 bit = 64 B` | 中部部分和区逻辑行 0，经 4 路 128 位端口并行访问 | 保存已完成像素快照，直至重量化读取完毕 |
| 当前计算累加值 | `16 × 32 bit = 64 B` | 引擎内部 `acc_buf` 工作寄存器 | 随卷积核位置逐拍更新，兼供池化、向量归约与 Softmax 复用 |

`vector_shared_store` 接入顶部片上共享暂存区块数 `i_cfg_scratch_banks`，按 `avail_banks = p_banks - i_cfg_scratch_banks` 动态校验容量上限：在固定四通道模式（`p_fixed_ps_channels = 1`）下，每块物理存储体已内置 4 条 128 位并行通道，最少仅需保留 1 块部分和存储体（`p_min_ps_banks = 1`），因此可在顶部片上共享暂存区占用 6 块（48 KiB）时同时维持 1 块输入激活与 1 块部分和正常运行；轮转模式下最少需保留 4 块部分和存储体（`p_min_ps_banks = 4`）。在 `vector_subsystem` 中，8 位 `vector_engine` 与 16 位 `s16_dw_backend` 通过 `s16_dw_mode_q` 互斥复用 `vector_shared_store` 的部分和读写端口，所有读取响应在请求上升沿后下一拍返回并由底层物理存储输出寄存器保持。

### 子系统模块组织与 DMA 写回

| 模块名 | 主要职责 |
| --- | --- |
| `vector_config_check` | 分阶段校验描述符字段、空间几何尺寸、零先写后读安全重叠及 32 位地址上界 |
| `vector_engine_control` | 维护向量主状态机、循环索引、`DW_FINISH` 折叠控制、完成排空与 `2'b01` / `2'b10` 错误码归并 |
| `vector_address` | 生成空间窗口描述符、权重/参数二维 DMA 命令、全局池化线性批次与一维向量地址 |
| `vector_operand_store` | 维护 4 组预取输入缓冲（`4 * TILE`）、行空间分布式 RAM 读址、对齐局部选通及参数/权重缓存接口 |
| `vector_add_s8_burst` | 64 位 AXI4 / 4 通道对齐 `ADD_S8` 突发快速通路，64 字节双子批次交错调度并直连 `vec_requant` |
| `vector_pe` | 有符号乘加、求和、最大值、最小值与逐元素乘法运算，支持 DW 与 S8 空间池化同通道前递 |
| `s16_dw_datapath` | 16 位空间深度卷积快照存储、延迟 64 位偏置注入、参数路径与 `s16_dw_backend` 写回桥 |
| `s16_spatial_pool` | 16 位空间平均池化 2 的幂次 3 拍快速通路、32 拍恢复式位串行除法器与最大池化单级并行钳位控制器 |
| `vec_requant` | 矩阵与向量共享的窄拉取逐通道重量化、4 通道倒数 AvgPool、并行 `ADD_S8/S16`、S16 宽模式与标量旁路引擎 |
| `vector_softmax` | 指数查表、累加、3 轮牛顿-拉夫逊定点倒数迭代与 48+18 位 RNE 输出缩放 |
| `vector_banked_writeback` | 单深直出打包移位写回控制器，支持任意字节偏移对齐与 `WSTRB` 生成 |
| `vector_shared_store` | 共享静态随机存取存储器的权重与 512 位部分和访问适配、同步返回与容量检查 |

VCE 与矩阵客户端共用 `axi_dual_block_dma`，参数读取与缓存输入读取分别设置允许地址区间，线性读突发自动按 4 KiB 边界与 256 拍上限切分，写路径经 `axi_write_page_guard` 保障 4 KiB 对齐约束。8 位输入、8 位加法操作数与 8 位输出支持任意字节对齐地址（通过 `WSTRB` 保护相邻字节），16 位输入须按 2 字节对齐，32 位参数与输出须按 4 字节对齐，所有张量基址须非零且末尾地址 `base + bytes < 2^32`。`vector_banked_writeback` 采用单深直出架构，接收单次打包后的字节或字结果并经双字滑窗按目标字节偏移对齐输出，在子系统顶层按 `s16_any` 与 `s16_output_dma_bridge` 互斥复用同一共享 DMA 写通道。

## 向最近偶数舍入数值规则

本节说明本项目 RV32IM 标量软件与当前标准硬件实现共同遵守的数值规则。8 位卷积、深度卷积、全连接、逐元素加法、平均池化及 TFLM Softmax 整数运算统一采用向最近偶数舍入（Round-to-Nearest-Even，简称 RNE）：取距离原值最近的整数，恰好位于两整数中点时选择偶数（如 `0.5 -> 0`、`1.5 -> 2`、`2.5 -> 2`、`-0.5 -> 0`、`-1.5 -> -2`、`-2.5 -> -2`）。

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
| `0x0b0` | `NPU_REG_VECTOR_OP` | 向量操作编码（`[3:0]`）与 16 位数据类型标志（`[4]`） |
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

单元级 RTL 测试覆盖通道尾部、不同 PE 数量、3×3 深度卷积、非缓存核形状、填充与步长组合、量化逐元素加法（含 `vector_add_s8_burst` 快速通路与安全重叠边界）、大小窗口池化（含 4 通道倒数 AvgPool 与 S16 2 的幂次快速通路）、非对齐字节地址、跨 4 KiB 突发切分以及总线随机等待。生产 C 驱动与 RTL 协同测试通过 AXI-Lite 提交真实算子任务，并在执行期间屏蔽处理器访问测试张量区域，确保运算完全由硬件完成。

端到端模型测试覆盖 MNIST CNN、MobileNetV1、DS-CNN 与 ResNet-8，软件与硬件对照采用一致的模型权重、输入样本、处理器配置、外部存储时序与编译优化等级，逐层输出均与 RNE 参考张量比对。叠加 Phase 1-B 与面积时序瘦身后，Verilator SoC 端到端单次推理周期收敛为 MNIST CNN `28,562` 周期、ResNet-8 `183,764` 周期、MobileNetV1 `422,216` 周期，全部模型保持 0-LSB 误差通过，详细运行步骤见 [完整模型测试](../verif/tflm/model_benchmark/README.md)。
