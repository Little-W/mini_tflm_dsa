# 统一 64 KiB 三路共享片上存储与源目的地址安全重叠优化

在嵌入式神经网络处理器（NPU）中，片上静态随机存取存储器（SRAM）容量通常受限于芯片面积与现场可编程门阵列（FPGA）块存储资源。当片上存储按固定比例切分为输入激活缓存（IA）、部分和缓冲（PS）与跨层临时存储区（Scratchpad）时，网络前段的高分辨率大激活层容易因临时存储区容量不足而溢出至外部总线，网络后段的高通道深层卷积又会因部分和缓冲空间偏小而产生频繁的跨通道排空停顿。与此同时，传统向量计算引擎（VCE）为了规避先写后读（WAR）数据冒险，通常采取严格的区间互斥策略，要求每层的输入张量与输出张量在地址空间中完全不相交，这进一步加剧了峰值激活层的片上容量压力。

针对上述问题，系统在硬件微架构、寄存器接口与离线编译调度三个层面协同引入两项机制：其一为基于单一物理存储池的 64 KiB 三路动态分区架构与片上地址拦截桥接；其二为满足零先写后读冲突（Zero-WAR）约束的源与目的地址（`src` 与 `dst`）安全重叠硬件判定逻辑。下文结合寄存器传输级（RTL）实现、驱动命令流接口、十六进制片上地址算例以及 MobileNetV1 峰值层实例给出技术说明。

![源与目的地址安全重叠及动态静态随机存取存储器分区](figures/src_dst_overlap_sram.png)

## 统一 64 KiB 三路动态分区架构与片上地址映射

### 物理存储池组织与自顶向下块映射

系统在 `rtl/npu/buffers/ia_ps_channel_ram.sv` 与 `rtl/npu/buffers/ia_ps_shared_ram.sv` 中实现了唯一的 64 KiB 片上统一物理存储池，取消了独立的物理 Scratchpad 阵列。该存储池由 8 个容量为 8 KiB 的物理存储块（Bank 0 至 Bank 7）构成，每个存储块均为 1 读 1 写（1R1W）同步存储体，数据位宽为 128 位（每块 512 行，每行 16 字节），支持 16 位逐字节写掩码。

在任务配置阶段，硬件按照寄存器设定将 8 个物理存储块严格划分为三个互斥区域：

- **输入激活缓存区（IA）**：占用低位连续存储块 `[0 .. ia_banks - 1]`。受限于低位地址交织译码逻辑，`ia_banks` 仅允许取 2 的整数次幂（`1`、`2` 或 `4`），并由硬件在 2 路 IA 端口上按低位块号进行交织访问。在 8 KiB 块粒度下，单个存储块即可提供 8 KiB 输入激活容量，满足 128 行输出环上限对应的复用深度需求。
- **部分和缓冲区（PS）**：占用中间连续存储块 `[ia_banks .. 7 - scratch_banks]`。在固定 4 通道模式下（`SHARED_MIN_PS_BANKS = 1`），系统至少为部分和保留 1 个物理存储块；在非固定通道模式下（`SHARED_MIN_PS_BANKS = 4`），至少保留 4 个物理存储块。
- **跨层临时存储区（Scratchpad）**：占用顶部连续存储块 `[8 - scratch_banks .. 7]`。在 8 × 8 KiB 且固定部分和通道配置下，由于物理 Bank 0 恒定保留给输入激活缓存且部分和至少占用 1 个存储块，`scratch_banks` 的合法取值范围为 `0` 至 `6`（对应 0 KiB 至 48 KiB 容量），复位默认值为 `LOCAL_SRAM_DEFAULT_BANKS = 6`（即 16 KiB IA 与 PS 共享区间加上 48 KiB Scratchpad）。

为了支持神经网络推理中段的无搬移重分区，物理存储池对 Scratchpad 端口采用了**自顶向下映射**规则：相对块号 `sp_rel_bank = 0` 映射至物理 Bank 7，`sp_rel_bank = 1` 映射至物理 Bank 6，一般地，物理块 `sb`（`1 <= sb <= 7`）归属 Scratchpad 的条件为 `(7 - sb) < cfg_scratch_banks`。这一映射方向使低偏移地址区间始终固定在最高编号的物理存储块中。当推理中段将 `scratch_banks` 由 6 调降至 4 时，位于 `[0xF000_0000, 0xF000_8000)` 范围内的活跃张量继续驻留在物理 Bank 7 至 Bank 4，无需任何数据拷贝，而被释放的物理 Bank 2 与 Bank 3 立即并入中间的部分和区域，使部分和容量从 8 KiB 扩展至 24 KiB。

### 片上地址空间拦截与 64 位至 128 位总线桥接

片上 Scratchpad 在系统总线地址空间中固定映射于基址 `LOCAL_BASE_ADDR = 32'hF000_0000`。位于 `rtl/axi_top/npu_local_sram_router.sv` 中的地址路由器挂载在神经网络处理器聚合主端口与外部 AXI4 互联之间，依据当前有效字节容量 `eff_sram_bytes = cfg_shared_scratch_banks * 8192` 计算拦截上界 `local_end_addr = 32'hF000_0000 + eff_sram_bytes`。

当有效容量非零且 AXI4 读地址通道或写地址通道的起始地址满足 `32'hF000_0000 <= addr < local_end_addr` 时，路由器拦截该事务并将其直接桥接至 `npu_top` 内部统一存储池的 128 位 Scratchpad 端口：

- **写通路**：支持最多 8 笔按序在途写事务。路由器将 64 位 AXI4 写数据复制拼接为 128 位宽，并依据 64 位字地址最低位 `wr_w_beat_addr[0]` 将 8 位 `s_axi_wstrb` 移位生成 16 位逐字节写掩码 `o_sp_wr_mask`，以零等待周期完成突发写入并在本地返回 `OKAY` 写响应。
- **读通路**：支持最多 8 笔按序在途读事务。路由器以 1 拍同步读延迟从 128 位物理存储端口取回数据，再依据锁存的通道选择位 `loc_r_lane_q` 切分输出低 64 位或高 64 位返回至 AXI4 读数据通道。
- **外部直通与关闭模式**：所有未落入片上拦截区间的访问请求均以零气泡直通外部 AXI4 总线；当 `cfg_shared_scratch_banks = 0` 时，拦截逻辑关闭，全部 64 KiB 物理存储归属 IA 与 PS 使用。

### 寄存器控制接口与命令流动态重分区

寄存器接口文件 `rtl/axi_top/npu_axil_reg_if.sv` 与驱动头文件 `drivers/dsa_memory.h` 定义了统一存储池的配置与能力查询寄存器，其主要偏移与行为如下表所示。

| 寄存器名称 | 偏移地址 | 读写属性 | 功能说明与动态联动规则 |
| :--- | :--- | :--- | :--- |
| `NPU_REG_SHARED_TOTAL_BYTES` | `0x100` | 只读 | 返回扣除 Scratchpad 后可供 IA 与 PS 使用的有效总字节数 |
| `NPU_REG_SHARED_BANK_BYTES` | `0x104` | 只读 | 返回单个物理存储块的字节容量（8,192 字节） |
| `NPU_REG_IA_BANKS` | `0x108` | 读/写 | 配置分配给 IA 的存储块数量，写入时校验 `ia + scratch + min_ps <= 8` |
| `NPU_REG_SHARED_SCRATCH_BANKS` | `0x118` | 读/写 | 配置分配给 Scratchpad 的顶部块数（`0..6`）；若与当前 IA 块数之和超限，硬件自动将 IA 块数回退为 1 |
| `NPU_REG_SHARED_SCRATCH_BYTES` | `0x11C` | 只读 | 返回当前有效的 Scratchpad 字节容量，直接驱动地址路由器拦截边界 |
| `NPU_REG_PS_POOL_BYTES` | `0x134` | 只读 | 返回扣除 Scratchpad 与 IA 后的当前部分和可用字节容量 |

在硬件命令流模式下，软件无需依赖中央处理器中断介入，可直接调用 `drivers/dsa_cmd_stream.h` 中的 `dsa_cmd_builder_emit_sram_scratch_banks(b, scratch_banks, ia_banks, emit_wait_idle)` 将重分区指令嵌入命令缓冲区。该函数首先按需发射一条 `WAIT_IDLE` 指令，等待前序神经网络层排空片上读写流水线，随后依次写入 `NPU_REG_SHARED_SCRATCH_BANKS`（`0x118`）与 `NPU_REG_IA_BANKS`（`0x108`），使后续层立即在新的存储分区下启动。

## 零先写后读冲突的源目的地址重叠硬件判定条件

### 区间相交检测与错误拒绝机制

在向量计算引擎内部，`rtl/npu/conv/vector/vector_control.sv` 中的 `vector_config_check` 状态机在任务启动前对所有输入读取区间与输出写入区间执行严格的地址范围校验。状态机首先在 `CALCULATE` 与 `CAPTURE` 阶段复用单个 16 × 16 乘法器计算出输出张量、输入张量、权重以及空间安全余量对应的字节长度；随后在 `RANGE_SELECT`、`RANGE_ADD` 与 `RANGE_COMPARE` 阶段遍历索引 `range_index = 0..5`（索引 `0` 为输出区间 `output_base`，索引 `1` 为主输入区间 `input_base`，索引 `2` 为右操作数、权重或查找表区间 `rhs_base`，索引 `3` 至 `5` 分别为深度可分离卷积的偏置 `bias_base`、量化乘数 `multiplier_base` 与量化移位 `shift_base`）。

对每个启用的读取区间 `range_index != 0`，硬件计算 33 位右端地址 `range_end_q = range_base_q + range_bytes_q` 与 33 位地址差值 `range_delta_q = {1'b0, range_base_q} - {1'b0, cfg.output_base}`，并定义：

- 区间不相交条件：`range_before_output = ({1'b0, cfg.output_base} >= range_end_q)` 或 `output_before_range = ({1'b0, range_base_q} >= output_end_q)`；
- 反向或原地方向标志：`output_le_range = !range_delta_q[32]`，等价于 $\text{dst} \le \text{src}$，其非负偏移量为 $\Delta = \text{range\_delta\_val} = \text{src} - \text{dst}$。

在 `RANGE_COMPARE` 阶段，只要读取区间存在零长度、字节数溢出、32 位地址空间回绕（`range_end_q[32] == 1`），或者与输出区间存在交集且不满足 `safe_overlap_ok`，配置检查器便立即置位 `error_int <= 1` 并终止任务配置。主控制器 `vector_engine_control` 在 `CHECK_WAIT` 状态检测到 `config_check_done && config_check_error` 后，将任务错误状态编码锁存为 `err = 2'b01`，拒绝启动数据搬运与算术写回，从而在硬件层面杜绝非法重叠导致的源数据损坏。

![统一 64 KiB SRAM 三路路由仲裁与 Zero-WAR 安全地址重叠时序图](figures/timing_sram_router_overlap.png)

### 分算子精确允许条件

综合矩阵引擎数据流特性与 `vector_config_check` 中的综合判定信号 `safe_overlap_ok = zo_overlap_ok || add_overlap_ok || softmax_overlap_ok || spatial_overlap_ok`，各类算子的零先写后读冲突允许条件与拦截规则如下：

| 算子类别 | 允许重叠的源区间 | 精确允许条件 | 拒绝条件与硬件行为 |
| :--- | :--- | :--- | :--- |
| 二维卷积与通用矩阵乘法（Conv2D / GEMM） | 输入激活区间 | 离线编译器按严格单调行序排布，满足 $\text{dst} < \text{src}$ 且预留大于单组读取与卷积核感受野的前瞻安全余量 | 矩阵引擎不经向量检查器，由离线编译器（`npuc_compiler.py`）在规划阶段禁止不满足安全余量的重叠方案 |
| 逐元素加法（`ADD_S8` / `ADD_S16`） | 左输入（`range_index = 1`）或右输入（`range_index = 2`） | $\text{dst} \le \text{src}_1$（与左输入重叠时）且 $\text{dst} \le \text{src}_2$（与右输入重叠时），允许 $\Delta = 0$ 原地覆写 | 任一相交输入区间满足 $\text{dst} > \text{src}$ 时，硬件返回 `err = 2'b01`；检测到重叠时自动退出 `ADD_S8` 突发快速通路并由标准向量流水线按序执行 |
| 归一化指数函数（`SOFTMAX_S8`） | 主输入激活区间（`range_index = 1`） | $\text{dst} \le \text{src}$，允许原地覆写与向低地址偏移重叠 | 若 $\text{dst} > \text{src}$，或输出区间与 1,024 字节指数查找表（`range_index = 2`）存在任意交集，均返回 `err = 2'b01` |
| 空间池化（`AVGPOOL` / `MAXPOOL` / `MINPOOL`） | 主输入激活区间（`range_index = 1`） | 同时满足 $\text{dst} \le \text{src}$、`output_w <= input_w`、$\Delta \ge \text{safe\_margin\_bytes}$ 以及通道数对齐约束 | 违反任意一项空间不等式、余量溢出或通道未对齐时，硬件返回 `err = 2'b01` |
| 深度可分离卷积（`DW_S8` / `DW_S16`） | 主输入激活区间（`range_index = 1`） | 与空间池化共用 `spatial_overlap_ok` 判定逻辑 | 违反空间重叠不等式，或输出区间与权重、偏置、乘数、移位参数区间（`range_index = 2..5`）存在任意交集时，均返回 `err = 2'b01` |
| 零阶优化向量模式（`zo_ema` / `zo_upd`） | `zo_ema` 对应 `range_index = 1`；`zo_upd` 对应 `range_index = 2` | 仅允许精确原地覆写（$\text{dst} = \text{src}$，即 $\Delta = 0$） | 非原地相交或其它区间相交均返回 `err = 2'b01` |

对于归属于空间算子类别（`spatial = !zo_any && (cfg.op <= MINPOOL_S8)`）的深度可分离卷积与三类空间池化，硬件在 `vector_config_check` 的阶段 8 与阶段 9 计算最小前瞻安全余量 `safe_margin_bytes_q`：

1. **降采样零余量分支**：当纵向步长与横向步长均满足 `stride_h >= 2`、`stride_w >= 2`，且顶部填充与左侧填充严格小于对应步长（`pad_top < stride_h` 且 `pad_left < stride_w`）时，输出像素坐标推进速度恒不超过输入采样窗口的推进速度，硬件判定 `spatial_stride_zero_margin = 1` 并将 `safe_margin_bytes_q` 置零，允许精确原地重叠（$\Delta = 0$）。
2. **一般空间余量分支**：其余情况下，为了防止首行或首列填充导致输出写指针提前越过输入读取坐标，硬件按单个元素字节宽度 `elem_bytes`（8 位模式为 1，16 位模式为 2）计算安全余量：
   $$\text{safe\_margin\_bytes} = (\text{pad\_top} \times \text{input\_w} + \text{pad\_left}) \times \text{input\_c} \times \text{elem\_bytes}$$
   并要求无高位溢出（`!safe_margin_ovf_q`）且地址差值满足 $\Delta \ge \text{safe\_margin\_bytes}$。
3. **多通道分块对齐约束**：当输入通道数超过向量引擎单次并行通道宽度（`input_c > TILE`，其中 `TILE = 16`）时，向量引擎按通道分组执行外层循环、按空间位置执行内层循环。为了保证前一组通道写回结果时不覆盖后一组通道尚未读取的输入像素，硬件额外要求 `spatial_delta_c_aligned` 成立，即满足 $\Delta = \text{safe\_margin\_bytes}$ 或单像素通道字节数 `spatial_c_bytes = input_c * elem_bytes` 为 2 的整数次幂且 $\Delta$ 整除 `spatial_c_bytes`。

对于点卷积与标准二维卷积，离线编译器 `scripts/models/npuc_compiler.py` 中的 `_min_overlap_footprint` 函数依据数据流模式（权重驻留 WS 或输入驻留 IS）与复用因子 `r_reuse` 计算单组并发像素数 `group_pix`：在权重驻留模式下取 `group_pix = 16 * r_reuse`，在输入驻留且输出通道仅占单个分块组时取 `group_pix = 16`。对于 $1 \times 1$ 点卷积，编译器要求预留 `group_pix * input_c + 256` 字节安全余量；对于多行感受野卷积，进一步按 `(ceil(group_pix / output_w) * stride_h + (kernel_h - 1)) * input_w * input_c + 256` 字节计算安全余量，确保在片上矩阵写回流水线满负荷运行时不存在任何先写后读冒险。

上述硬件检查逻辑已通过回归验证：涵盖点卷积、逐元素加法、Softmax、空间池化与深度可分离卷积等不同步长、填充与通道配置的 37 项正向安全重叠用例（37/37）全部实现零最低有效位（0-LSB）误差精确通过；涵盖反向余量不足、前向非法重叠、参数或查找表区间相交以及多通道非对齐偏移的 9 项负向边界用例全部由硬件以错误码 `err = 2'b01` 准确拦截。

## 十六进制片上字节地址正反对照算例

下文以片上 Scratchpad 绝对地址（基址 `0xF000_0000`）构造一组完整的正反对照算例，分别演示合法反向重叠的逐像素读写指针推进，以及非法前向先写后读重叠在 `vector_control.sv` 中的硬件拦截过程。

### 算例一：合法反向重叠的逐像素读写指针推进（`dst_base <= src_base`）

以向量引擎深度可分离卷积 `DW_S8` 为例，设定输入与输出尺寸均为 $16 \times 16 \times 16$（`elem_bytes = 1`，单像素占 16 字节即 `0x10`，整张量长度 `4,096` 字节即 `0x1000`），卷积核 $3 \times 3$、步长 `stride_h = stride_w = 1`、填充 `pad_top = pad_left = 1`：

- **地址配置**：输入区间 `[0xF000_1200, 0xF000_2200)`（`src_base = 0xF000_1200`），输出区间 `[0xF000_1000, 0xF000_2000)`（`dst_base = 0xF000_1000`），重叠区为 `[0xF000_1200, 0xF000_2000)`（长度 `0x0E00` = 3,584 字节）。
- **配置期硬件计算**：
  1. 空间安全余量：`safe_margin_bytes_q = (1 * 16 + 1) * 16 * 1 = 272 = 32'h0000_0110`；
  2. 33 位地址差：`range_delta_q = {1'b0, 32'hF000_1200} - {1'b0, 32'hF000_1000} = 33'h0_0000_0200`；
  3. 条件校验：`output_le_range = !range_delta_q[32] = 1`、`range_delta_val = 0x0200 >= 0x0110`、`output_w (16) <= input_w (16)`、`input_c (16) <= TILE (16)`，综合得 `spatial_overlap_ok = 1` 与 `safe_overlap_ok = 1`，状态机转入 `CONFIGURE` 并以 `err = 2'b00` 启动执行。
- **逐像素读写指针推进轨迹**：每个输出像素 `p = oy * 16 + ox` 写回 16 字节 `[dst_base + p * 0x10, dst_base + (p + 1) * 0x10)`，其 3 × 3 采样窗口在输入张量中访问的最低有效像素行号为 `iy_min = max(0, oy - 1)`，对应未释放源数据下界 `R_min(p) = src_base + (iy_min * 16 + max(0, ox - 1)) * 0x10`：

| 输出像素索引 `p` | 输出坐标 `(oy, ox)` | 输出写回字节区间 `[W_start, W_end)` | 当前窗口最低有效源地址 `R_min(p)` | 源读下界领先写尾距离 `R_min - W_end` | 重叠区安全状态 |
| ---: | :---: | :--- | :--- | ---: | :--- |
| `0` | `(0, 0)` | `[0xF000_1000, 0xF000_1010)` | `0xF000_1200`（`iy=0, ix=0`） | `+0x01F0`（496 B） | 写指针位于独享低区 |
| `15` | `(0, 15)` | `[0xF000_10F0, 0xF000_1100)` | `0xF000_12E0`（`iy=0, ix=14`） | `+0x01E0`（480 B） | 第 0 行输出写完，未入重叠区 |
| `31` | `(1, 15)` | `[0xF000_11F0, 0xF000_1200)` | `0xF000_12E0`（`iy=0, ix=14`） | `+0x00E0`（224 B） | 写尾抵达重叠起点 `0xF000_1200`，输入第 0 行消费完毕 |
| `32` | `(2, 0)` | `[0xF000_1200, 0xF000_1210)` | `0xF000_1300`（`iy=1, ix=0`） | `+0x00F0`（240 B） | 首次写入重叠起点，窗口下界已越过第 0 行至 `0xF000_1300` |
| `255` | `(15, 15)` | `[0xF000_1FF0, 0xF000_2000)` | `0xF000_20E0`（`iy=14, ix=14`） | `+0x00E0`（224 B） | 末像素写回结束，全过程零先写后读冲突 |

### 算例二：非法前向先写后读重叠拦截（`src_base < dst_base < src_end`）

保持相同的 4 KiB（`0x1000` 字节）张量长度，将输出区间向高地址前移，构造非法前向重叠（对 `ADD_S8`、`SOFTMAX_S8`、`DW_S8` 与空间池化均适用）：

- **非法前向地址配置**：输入区间 `[0xF000_1000, 0xF000_2000)`（`src_base = 0xF000_1000`、`src_end = 0xF000_2000`），输出区间 `[0xF000_1400, 0xF000_2400)`（`dst_base = 0xF000_1400`、`dst_end = 0xF000_2400`），满足 `src_base < dst_base < src_end`，重叠区间 `[0xF000_1400, 0xF000_2000)` 内尚未被后续像素读取的源数据将在写入早期像素时被提前覆写。
- **`vector_control.sv` 逐信号硬件拦截路径**：
  1. **相交判定（`RANGE_COMPARE`, `range_index = 1`）**：`range_before_output = (33'h0_F000_1400 >= 33'h0_F000_2000) = 1'b0`，`output_before_range = (33'h0_F000_1000 >= 33'h0_F000_2400) = 1'b0`，硬件确认输入与输出区间相交。
  2. **33 位借位减法**：`range_delta_q = {1'b0, 32'hF000_1000} - {1'b0, 32'hF000_1400} = 33'h1_FFFF_FC00`。
  3. **方向标志清零**：最高位 `range_delta_q[32] = 1'b1`，因此 `output_le_range = !range_delta_q[32] = 1'b0`。
  4. **安全重叠门控拒绝**：`add_overlap_ok`、`softmax_overlap_ok`、`spatial_overlap_ok` 与 `zo_overlap_ok` 全部与 `output_le_range` 相与，结果 `safe_overlap_ok = 1'b0`。
  5. **错误锁存与阻断执行**：`vector_config_check` 立即置位 `error_int <= 1'b1` 并跳转至 `COMPLETE`；主控制器 `vector_engine_control` 在 `CHECK_WAIT` 状态检测到 `config_check_done && config_check_error` 后将 `error_local` 置为 `2'b01` 并进入 `FAILED` 状态，完全屏蔽后续 DMA 读取与结果写回，同时通过 `o_npu_last_err` / `REG_STATUS` 向上层返回错误码 `2'b01`。

此外，若将算例一的 `DW_S8` 反向偏移缩减至不足安全余量（例如 `src_base = 0xF000_1080`、`dst_base = 0xF000_1000`），虽然 `range_delta_q = 33'h0_0000_0080` 满足 `output_le_range = 1`，但 `range_delta_val = 0x0080`（128 字节）小于 `safe_margin_bytes_q = 0x0110`（272 字节），`spatial_overlap_ok` 仍被置为 `1'b0`，硬件同样在 `RANGE_COMPARE` 阶段阻断任务并上报 `err = 2'b01`。

## MobileNetV1 L02 层 48 KiB 安全反向重叠实例推导

以视觉唤醒词（VWW，$96 \times 96 \times 3$）MobileNetV1 模型为例，基准测试程序 `artifacts/sram_opt/bench_mobilenetv1_48k_overlap.cc` 展示了如何联合应用 48 KiB 统一片上 Scratchpad、安全反向重叠与推理中段动态重分区，使整网全部 31 层的中间特征图驻留于 64 KiB 片上统一存储之中。

### 峰值层容量瓶颈与反向重叠安全余量证明

模型前段各层的特征图尺寸在 L02 层（`Conv1x1_48x48x8->16`，输入 $48 \times 48 \times 8$，输出 $48 \times 48 \times 16$）达到峰值：输入张量占 $18\text{ KiB}$（`0x4800` 字节），输出张量占 $36\text{ KiB}$（`0x9000` 字节）。若采用传统的互不相交双缓冲布局，L02 层需要 $18 + 36 = 54\text{ KiB}$ 连续临时存储空间，超出 16 KiB + 48 KiB 分区下 48 KiB（`0xC000` 字节）的片上 Scratchpad 上限。

借助反向安全重叠策略，系统将前段各层的片上基址（相对 `0xF000_0000` 的字节偏移）规划如下：

1. **L00 层（`Conv3x3s2_96x96x3->8`）**：将 18 KiB 输出写入低地址段 `[0xF000_0000, 0xF000_4800)`。
2. **L01 层（`DW3x3_48x48x8`）**：自 `[0xF000_0000, 0xF000_4800)` 读取输入，将 18 KiB 输出写入 48 KiB 空间的高地址段 `[0xF000_7800, 0xF000_C000)`，与 L00 输出区间互不相交。
3. **L02 层（`Conv1x1_48x48x8->16`）**：输出通道数 $C_{\text{out}} = 16$ 恰好构成 1 个矩阵分块，硬件按严格单调的像素行序逐像素计算并写回。其输入区间位于 `[0xF000_7800, 0xF000_C000)`（共 $48 \times 48 = 2{,}304$ 个像素，每像素 8 字节），输出区间位于 `[0xF000_0000, 0xF000_9000)`（共 $2{,}304$ 个像素，每像素 16 字节），两者在 `[0xF000_7800, 0xF000_9000)` 形成长度为 $6\text{ KiB}$（6,144 字节）的重叠区，总片上占用压缩至 48 KiB。

该布局的零先写后读冲突安全性可通过像素索引 $p \in [0, 2{,}303]$ 严格证明：

- 重叠区间 `[0xF000_7800, 0xF000_9000)` 覆盖输入张量的第 $0$ 号至第 $767$ 号像素（共 $6{,}144 / 8 = 768$ 个输入像素）。
- 输出写回指针按每像素 16 字节单调递增，其首次触及重叠区起点 `0xF000_7800`（相对偏移 30,720 字节）发生在像素索引 $p = 30{,}720 / 16 = 1{,}920$ 处。
- 此时输入读取进度已经推进至第 $1{,}920$ 号像素（`0xF000_B400`），领先重叠区末端（第 $768$ 号像素，`0xF000_9000`）共 $1{,}920 - 768 = 1{,}152$ 个像素，换算为字节距离即提供 $1{,}152 \times 8 = 9{,}216$ 字节（9 KiB）的前瞻安全余量。
- 进一步对任意像素 $p \in [0, 2{,}303]$ 考察输入读取右端偏移 $R(p) = 30{,}720 + 8(p + 1)$ 与输出写回右端偏移 $W(p) = 16(p + 1)$ 之差：
  $$R(p) - W(p) = 30{,}720 - 8(p + 1) \ge 30{,}720 - 8 \times 2{,}304 = 12{,}288\text{ 字节}$$
  即便执行至末像素 $p = 2{,}303$，输出写回止步于 `0xF000_9000`（36,864 字节），而输入读取已到达 `0xF000_C000`（49,152 字节），写回指针在全过程中始终落后于读取指针至少 12 KiB，从数学上杜绝先写后读冲突。

下表列出 L02 层关键里程碑像素对应的绝对十六进制读写指针：

| 像素索引 `p` | 输入读取区间 `[R_start, R_end)` | 输出写回区间 `[W_start, W_end)` | 读尾领先写尾 `R_end - W_end` | 阶段说明 |
| ---: | :--- | :--- | ---: | :--- |
| `0` | `[0xF000_7800, 0xF000_7808)` | `[0xF000_0000, 0xF000_0010)` | `0x77F8`（30,712 B） | 首像素启动 |
| `767` | `[0xF000_8FF8, 0xF000_9000)` | `[0xF000_2FF0, 0xF000_3000)` | `0x6000`（24,576 B） | 重叠区全部 768 个源像素已读取完毕 |
| `1919` | `[0xF000_B3F8, 0xF000_B400)` | `[0xF000_77F0, 0xF000_7800)` | `0x3C00`（15,360 B） | 写指针抵达重叠区边界前 1 像素 |
| `1920` | `[0xF000_B400, 0xF000_B408)` | `[0xF000_7800, 0xF000_7810)` | `0x3BF8`（15,352 B） | 写指针首次进入重叠区，读指针已超重叠末端 9 KiB |
| `2303` | `[0xF000_BFF8, 0xF000_C000)` | `[0xF000_8FF0, 0xF000_9000)` | `0x3000`（12,288 B） | 末像素完成，全程最小间距 12 KiB |

### 后续层衔接与推理中段动态重分区

完成 L02 层后，L03 层（`DW3x3s2_48x48x16`，输出 $24 \times 24 \times 16 = 9\text{ KiB}$）读取 `[0xF000_0000, 0xF000_9000)` 并将结果写入 `[0xF000_9000, 0xF000_B400)`，在不重叠条件下继续保持在 48 KiB 界内。随后的 L04 至 L06 层特征图降至 18 KiB，在 `slotA = 0xF000_0000` 与 `slotB_48k = 0xF000_6000` 之间交替双缓冲运行（总占用不超过 42 KiB）。

进入网络中后段后，激活尺寸随空间降采样进一步缩减至 9 KiB 及以下（L07 层输出为 4.5 KiB，L08 层及后续层均不超过 9 KiB），而通道维度上升至 64、128 乃至 256，计算瓶颈从临时存储容量转向部分和缓冲深度。系统利用自顶向下物理块映射特性，在活跃数据集中于低地址 32 KiB 区间后，于命令流中通过 `dsa_cmd_builder_emit_sram_cfg_auto`（底层调用 `dsa_cmd_builder_emit_sram_scratch_banks` 并设置 `emit_wait_idle = 1`）将 `NPU_REG_SHARED_SCRATCH_BANKS` 从 6 动态切换为 4：

- **切换前（L00 层至 L07 层或 L08 层）**：采用 16 KiB IA 与 PS 共享区间（8 KiB IA + 8 KiB PS）与 48 KiB Scratchpad 分区，容纳 L02 峰值 36 KiB 输出与 18 KiB 输入的反向重叠布局。
- **切换后（网络后段高通道层至 L29 层）**：采用 32 KiB IA 与 PS 共享区间（8 KiB IA + 24 KiB PS）与 32 KiB Scratchpad 分区，特征图在 `slotA = 0xF000_0000` 与 `slotB_32k = 0xF000_4000` 之间双缓冲切换（占用不超过 25 KiB），同时将部分和物理存储容量扩大至原来的 3 倍，减少深层点卷积的跨通道输出排空停顿。

在全部激活张量驻留片上的执行模式下，整网前向推理输出的 FNV-1a 校验哈希与软件参考值 `0x7e436801` 逐位一致，验证了统一三路动态分区与安全反向重叠机制的正确性。
