# 软件驱动与 NPUC v2 离线编译体系

本工程的软件栈由底层 NPU 寄存器与命令流驱动、TensorFlow Lite for Microcontrollers（TFLM）单个自定义算子运行时，以及 NPUC v2 离线预计算编译器三部分组成。离线编译器在宿主机侧预先完成统一 64 KiB SRAM 分区、张量放置、通用矩阵乘法（GEMM）分块参数求解、权重重排、量化参数换算以及 64 位硬件命令流编码，片上微控制器在模型准备阶段仅需拷贝预先生成的命令流并修补重定位地址，即可通过硬件命令流取指引擎完成整网推理。

## 驱动软件架构

驱动代码位于 `drivers/` 目录，按功能划分为基础加速接口、共享存储与分块调度库以及硬件命令流接口三个层次，完整寄存器偏移与位域定义见 [寄存器说明](../drivers/registers_v2.md)。

| 模块文件 | 主要职责 | 关键接口与常量 |
|---|---|---|
| `drivers/dsa_accel.h`、`drivers/dsa_accel.c` | AXI-Lite 内存映射寄存器访问、矩阵乘法同步与中断驱动、PicoRV32 中断号 3 完成管理 | `DSA_MMIO_BASE`（`0x1000_0000`）、`dsa_matmul_plan`、`dsa_matmul_execute`、`dsa_matmul_start_irq`、`dsa_irq_enable` |
| `drivers/dsa_memory.h`、`drivers/dsa_memory_schedule.h` | 共享 SRAM 能力查询、三路分区寄存器控制与部分和存储策略管理 | `NPU_REG_IA_BANKS`（`0x108`）、`NPU_REG_SHARED_SCRATCH_BANKS`（`0x118`）、`NPU_REG_PS_CONTROL`（`0x120`）、`dsa_set_ps_force_raw` |
| `drivers/gempact_tiling.h` | 主机侧与片上共用的分块几何、容量上界与数据流代价计算函数 | `gempact_plan_tiling`、`gempact_plan_capacity`、`gempact_plan_dispatch`、`gempact_plan_device_exhaustive` |
| `drivers/dsa_conv.h`、`drivers/dsa_vector.h`、`drivers/dsa_softmax.h` | 硬件二维卷积、VCE 算子与 Softmax 查找表准备接口 | `dsa_prepare_conv_s8`、`dsa_prepare_spatial_s8`、`dsa_softmax_prepare` |
| `drivers/dsa_cmd_stream.h` | Plan C 64 位硬件命令流编码、命令构建器、动态重分区指令发射与执行控制 | `dsa_cmd_encode`、`dsa_cmd_builder_t`、`dsa_cmd_patch_data`、`dsa_cmd_stream_execute` |

### 64 位硬件命令字编码与执行流程

`drivers/dsa_cmd_stream.h` 定义了面向硬件命令流取指引擎（Plan C）的 64 位定长指令格式。每条命令字的高 2 位（`[63:62]`）编码操作类型，第 `[43:32]` 位编码 12 位寄存器字节偏移，低 32 位（`[31:0]`）存放写入寄存器的 32 位数据或突发计数：

| 操作码 | 常量名称 | 字段语义 | 硬件执行行为 |
|---:|---|---|---|
| `0` | `DSA_CMD_OP_WRITE_REG` | `[43:32]` 为寄存器偏移，`[31:0]` 为写入值 | 向指定 NPU 寄存器写入 32 位配置字；当写入 `NPU_REG_CTRL`（`0x000`）且 `START=1` 时启动该层计算，取指引擎自动暂停直至该层执行结束 |
| `1` | `DSA_CMD_OP_WAIT_IDLE` | 保留字段置零 | 等待当前计算引擎与数据通路全部排空，用于跨层修改共享 SRAM 分区之前 |
| `2` | `DSA_CMD_OP_END` | 保留字段置零 | 标志整条命令流结束，硬件置位完成状态并可触发中断 |
| `3` | `DSA_CMD_OP_BURST_NEXT` | `[7:0]` 为后续连续命令条数 `count` | 指示取指引擎按突发事务连续预取后续 `count` 条 64 位命令字，降低逐条取指的 AXI 握手延迟 |

命令流提交由 `dsa_cmd_stream_execute(const uint64_t *cmds, uint32_t count)` 完成：首先校验命令流基址 8 字节对齐以及命令条数不超过 65535，确认 `NPU_REG_CMD_STATUS`（`0x158`）未处于忙状态后，向 `NPU_REG_CMD_BASE_ADDR`（`0x150`）写入物理基址并清除旧的完成标志；随后插入内存屏障（RISC-V 平台下执行 `fence iorw, iorw`），确保内存中已修补的命令字对 NPU AXI4 主端口可见；最后向 `NPU_REG_CMD_CTRL`（`0x154`）写入 `NPU_CMD_CTRL_START | (count << 16)` 启动硬件取指，并轮询 `NPU_REG_CMD_STATUS` 直至完成位拉高并返回错误码字段。在需要跨层调整片上存储分区时，命令构建器通过 `dsa_cmd_builder_emit_sram_scratch_banks` 插入 `WAIT_IDLE`、`NPU_REG_SHARED_SCRATCH_BANKS` 与 `NPU_REG_IA_BANKS` 写指令。

## TFLM 单算子接入与 v2 快速加载流程

部署模型存放于 `drivers/tflm/models/`，模型清单由 `registry.json` 统一维护。常用构建与仿真命令如下：

```bash
make model-list
make model-select MODEL=<名称>
make model-build
make vcs-tflm
```

修改后的 NMSIS 位于 `drivers/tflm/NMSIS/`，TFLM 工程内部通过相对符号链接引用模型与依赖库，目录组织与扩展选项见 [TFLM 说明](../drivers/tflm/README.md)。

### 单个 `NPU_CMD_STREAM` 自定义算子接口

为消除逐层返回主机处理器解释器调度所带来的控制开销，整个神经网络子图被打包为单个标准 TFLM 自定义算子 `NPU_CMD_STREAM`，实现位于 `drivers/tflm/npu_cmd_stream_op.h` 与 `drivers/tflm/npu_cmd_stream_op.cc`，通过 `Register_NPU_CMD_STREAM()` 注册 `Init`、`Prepare` 与 `Eval` 三个生命周期回调。该算子在 FlatBuffer 模型中绑定两个输入张量与一个输出张量：输入 0 为网络输入激活张量，输入 1 为模型只读常量数据块张量，输出 0 为网络输出激活张量；算子的 `custom_initial_data` 字段携带计划头信息。

### v2 快速路径零片上编译加载机制

`Prepare` 阶段首先检查硬件是否支持命令流引擎（`dsa_cmd_stream_supported()`），随后读取 `custom_initial_data` 的前 16 字节公共前缀，校验魔数 `0x4E505543`（ASCII 字符串 `"NPUC"`）与 `num_layers > 0`，并依据 `version` 字段分发执行路径：

1. **v2 快速路径（`version == 2`，`PrepareV2`）**：片上微控制器不执行逐层调度、分块搜索、权重重排、量化乘数计算或命令流拼接。驱动校验 32 字节的 `NpuCmdStreamPlanHeaderV2` 与常量数据块内偏移 `blob_header_off` 处的 32 字节 `NpuCmdStreamBlobHeaderV2` 一致性后，按以下顺序完成初始化：
   - 若 `bhdr.scratch_bytes > 0`，向 TFLM 持久化缓冲区申请 `scratch_bytes + 64` 字节并向上对齐至 64 字节，得到片外暂存区基址 `scratch_base`；若中间激活全部驻留片上统一暂存区，则 `scratch_bytes == 0`，不申请片外暂存空间。
   - 申请 8 字节对齐的持久化命令流缓冲区，通过一次 `memcpy` 将常量数据块中预先编码好的 `uint64_t cmd_words[num_cmds]` 拷贝至可写内存。
   - 遍历紧凑的重定位表 `NpuCmdReloc[num_relocs]`，根据 `target_kind` 执行静态地址修补或动态修补点登记：
     - `kRelocWeightsBlob`（`2`）：调用 `dsa_cmd_patch_data` 将对应命令字低 32 位改写为 `blob_base + offset`；
     - `kRelocScratchArena`（`3`）：调用 `dsa_cmd_patch_data` 将对应命令字低 32 位改写为 `scratch_base + offset`；
     - `kRelocGraphIn`（`0`）与 `kRelocGraphOut`（`1`）：登记至 `OpData` 的 `in_patches` 与 `out_patches` 数组（上限各为 `kMaxPatchSites = 8` 项），留待推理执行时按实际张量地址修补；
     - 片上统一暂存区地址空间（`0xF000_0000 + offset`）在离线编译阶段已经固化在命令字中，不产生重定位条目。
2. **v1 兼容路径（`version == 1`）**：保留对早期计划格式的兼容，读取紧随 16 字节计划头之后的 `NpuCmdStreamLayerDesc`（每层 92 字节）数组，在片上逐层调用 `QuantizeMultiplier`、`PreparedPackWeights`、`PopulateSoftmaxVceTable` 与 `dsa_prepare_*` 现场生成命令流。

在 `Eval` 推理阶段，算子读取当前 `eval_input` 与 `eval_output` 的物理地址，仅当地址相对上一次推理发生变化（`in_addr != last_in_addr` 或 `out_addr != last_out_addr`）时，才对已登记的 `in_patches` 与 `out_patches` 执行 `dsa_cmd_patch_data`；随后仅发起一次 `dsa_cmd_stream_execute(data->cmds, data->cmd_count)` 调用，由硬件自动执行整网全部算子层。

## NPUC v2 离线预计算编译器数据流

NPUC v2 离线编译器实现在 `scripts/models/npuc_compiler.py`，并配合 `scripts/models/pack_mnist_cnn_cmd_stream.py`、`scripts/models/pack_resnet8_mobilenet_v2.py` 等模型打包脚本，将网络中间表示列表（`List[LayerIR]`）直接编译为常量数据块与 32 字节自定义选项头。整体编译与重定位数据流如下图所示。

![NPUC v2 离线编译与命令流重定位流程](figures/npuc_v2_compiler_flow.png)

### 支持算子与硬件融合类型

编译器通过 `LayerIR.kind` 统一描述 7 类计算层，并为每类算子生成与底层驱动一致的寄存器突发序列：

| 算子类型常量 | 枚举值 | 执行引擎 | 单层寄存器写命令数 | 离线预处理内容 |
|---|---:|---|---:|---|
| `LAYER_CONV2D` | `1` | 16×16 脉动阵列与硬件图像转列 | `37` | 16×16 块状权重重排、逐通道 Q31 乘数与移位预计算、延迟感知分块与分区求解 |
| `LAYER_CONV_ADD_FUSED` | `7` | 脉动阵列与输出端残差加法融合通路 | `44` | 在卷积预处理基础上编码 `NPU_REG_FUSE_CTRL`（`0x15C`）、`NPU_REG_FUSE_RHS_BASE`（`0x160`）、`NPU_REG_FUSE_ZP`（`0x164`）、`NPU_REG_FUSE_OUT_MULT`（`0x168`）与 `NPU_REG_FUSE_OUT_SHIFT`（`0x16C`）；后续非融合层前自动发射 `NPU_REG_FUSE_CTRL = 0` |
| `LAYER_FC` | `3` | 16×16 脉动阵列 | `26` | 16×16 块状权重重排、逐通道或逐张量 Q31 量化参数预计算、延迟感知分块与分区求解 |
| `LAYER_DWCONV2D` | `5` | VCE 向量引擎（`DSA_VECTOR_OP_DW_S8`） | `24` | 16 字节对齐权重、偏置、逐通道乘数与移位打包 |
| `LAYER_AVGPOOL2D` | `6` | VCE 向量引擎（`DSA_VECTOR_OP_AVGPOOL_S8`） | `24` | 空间几何、步长、膨胀率与填充参数编码 |
| `LAYER_MAXPOOL2D` | `2` | VCE 向量引擎（`DSA_VECTOR_OP_MAXPOOL_S8`） | `24` | 空间几何、步长、膨胀率与填充参数编码 |
| `LAYER_SOFTMAX` | `4` | VCE 向量引擎（`DSA_VECTOR_OP_SOFTMAX_S8`） | `6` | 按 gemmlowp 精确算法离线生成 256 项 Q0.31 指数查找表（`populate_softmax_vce_table`） |

### `compile_graph_v2` 编译五阶段流程

函数 `compile_graph_v2(layers, cfg)` 按以下五个步骤完成整图离线编译：

1. **中间激活放置与最小 `scratch_banks` 规划**：若 `LayerIR` 提供显式有向无环图（DAG）覆盖字段（`in_loc_override`、`in2_loc_override`、`out_loc_override` 与 `scratch_banks_override`，如 ResNet-8 残差分支），则直接按显式布局统计片上高水位与片外暂存区大小；否则计算偶奇边最大 64 字节对齐尺寸 `even_max` 与 `odd_max`，在保留至少 2 个物理存储体（1 个输入激活存储体与 1 个部分和存储体，`max_scratch_banks = total_banks - 2`）的前提下，优先采用片上互不重叠乒乓布局；当总需求超出 `max_scratch_banks` 与 `bank_bytes` 的乘积时，逐边尝试互不重叠放置或调用 `_min_overlap_footprint` 检查安全向后重叠条件，仍无法容纳的边则溢出至片外暂存区 `SCRATCH_ARENA`。
2. **权重重排与量化参数固化**：调用 `pack_rhs_weights_s8` 将 `[rows, depth]` 行主序 INT8 权重重排为 `[ceil(rows/16), ceil(depth/16), 16, 16]` 块状格式；调用与 `tflite::QuantizeMultiplier` 逐比特一致的 `quantize_multiplier` 生成 32 位定点数乘数与移位数组；对 Softmax 层生成 256 项 Q0.31 指数查找表。上述只读数据按 16 字节（Softmax 查找表按 4 字节）对齐依次写入常量数据块 `blob`。
3. **逐层延迟感知分区与分块求解**：对 `LAYER_CONV2D`、`LAYER_CONV_ADD_FUSED` 与 `LAYER_FC` 层调用 `solve_gemm_tiling`，结合当前层的 `scratch_banks`、输入输出片上驻留标记以及外部 AXI4 读取延迟参数，求解最优 `TilingPlan`。
4. **64 位命令流与重定位表生成**：遍历各层时，若当前层所需 `scratch_banks` 相对前一层发生变化，先插入一条 `DSA_CMD_OP_WAIT_IDLE`（首层除外），再发射 `NPU_REG_SHARED_SCRATCH_BANKS` 写指令；随后以 `DSA_CMD_OP_BURST_NEXT` 包裹该层全部寄存器写指令，并以 `NPU_REG_CTRL`（`START=1`）结尾。凡涉及常量数据块、片外暂存区或网络输入输出基址的命令字，均将立即数暂填为 `0` 并向 `relocs` 追加 `(cmd_idx, target_kind, offset)` 记录。全部层发射完毕后追加一条 `DSA_CMD_OP_END`。
5. **尾块拼接与自定义选项编码**：构造 32 字节 `NpuCmdStreamBlobHeaderV2`、重定位表字节流与 8 字节对齐的命令流字节流，以 8 字节对齐追加至常量数据块末尾并记录 `blob_header_off`，最后打包 32 字节 `custom_options` 返回。

## 延迟感知参数计算算法与模型二进制拼接格式

### 编译器内嵌延迟感知分块求解（`solve_gemm_tiling`）

`npuc_compiler.py` 中的 `solve_gemm_tiling` 函数依据 `CompilerConfig`（默认 `ext_read_latency = 8`、`total_sram_bytes = 65536`、`bank_bytes = 8192`、`ia_compact = False` 即每槽 512 字节、`rhs_tile_packed = True`、`ps_force_raw = True`、`max_oa_fifo_banks = 8`），在给定该层 `scratch_banks` 的约束下，联合搜索合法分区与分块参数：

1. **合法分区枚举**：依据 `_legal_ia_banks` 枚举满足 $N_{\text{IA}} \in \{1, 2, 4\}$ 且 $N_{\text{IA}} \le N_{\text{total}} - N_{\text{scratch}} - 1$ 的输入激活存储体数，令 $N_{\text{PS}} = N_{\text{total}} - N_{\text{scratch}} - N_{\text{IA}}$，计算部分和行数上限 $\text{ps\_rows\_cap} = (N_{\text{PS}} \cdot B_{\text{bank}}) / 64$ 与最大输入复用上界 $R_{\text{cap}} = \min(\max(1, \lfloor N_{\text{slots}} / 2 \rfloor), \text{max\_oa\_fifo\_banks})$。
2. **数据流与复用因子搜索**：对权重驻留模式（`is_mode = 0`）与输入驻留模式（`is_mode = 1`）两种方向，枚举硬件支持的 2 的幂次及特殊值 `25`（输入驻留逐通道模式禁止 `R = 25`）构成的 $(R, W)$ 候选对。对于多 $K$ 维度归约（$K_t > 1$），若 32 位原始部分和字节数超出 $B_{\text{PS}}$ 或有效行数超过目录上限 `1024`，则自动切换为 16 行切片帧模式（`DSA_PS_CTRL_RAW | DSA_PS_CTRL_FRAME | DSA_PS_CTRL_SLICE_16`）并计入切片调度开销。
3. **周期代价评估**：综合计算阵列流式计算周期 `array_cyc`（含输入驻留模式下二维卷积窗口生成与 DMA 延迟惩罚）、重排量化下限 `requant_cyc`、外部 AXI4 权重与量化参数突发读取周期 `wt_cyc`（权重驻留块状权重按 256 字节突发、输入驻留按 16 字节行突发，均计入 `ext_read_latency`）、片上（无启动延迟）或片外（按 128 字节读突发与 64 字节写突发计入外部延迟）激活访存周期 `act_r_cyc + act_w_cyc`、多 $K$ 维度归约边界部分和排空停顿 `stall_cyc` 以及组切换开销 `group_setup`：
   $$T_{\text{est}} = \max\!\big(\max(T_{\text{array}}, T_{\text{requant}}),\; T_{\text{wt}} + T_{\text{act,r}} + T_{\text{act,w}}\big) + T_{\text{stall}} + T_{\text{setup}}$$
4. **最优计划选取**：以 `(est_cycles, frames, is_mode, -ps_banks)` 字典序最小为准则，输出包含 `ia_banks`、`ps_banks`、`scratch_banks`、`ps_rows_cap`、`ia_reuse`、`w_reuse`、`row_groups`、`row_tail_tiles`、`col_groups`、`col_tail_tiles` 与 `ps_control` 的 `TilingPlan`。

若需在整网维度跨不同外部内存延迟档位联合评估静态分区与逐层动态分区，可结合 `sram_partition_opt.py` 中的 `solve_model_sram_plan()` 进行全局分析，完整数学建模与校准数据见 [共享存储容量与延迟感知分区算法](capacity.md)。

### NPUC v2 模型二进制拼接格式

NPUC v2 通过两个 32 字节小端结构体建立 TFLM 自定义选项与常量数据块尾部命令流之间的索引关系，所有结构体尺寸在 `drivers/tflm/npu_cmd_stream_op.h` 中通过 `static_assert` 约束。

**1. `NpuCmdStreamPlanHeaderV2`（32 字节，存储于 FlatBuffer `custom_options`）**

| 字节偏移 | 类型 | 字段名称 | 说明 |
|---:|---|---|---|
| `0x00` | `uint32_t` | `magic` | 固定魔数 `0x4E505543`（`"NPUC"`） |
| `0x04` | `uint32_t` | `version` | 计划版本号，v2 固定为 `2` |
| `0x08` | `uint32_t` | `num_layers` | 网络包含的算子层总数 |
| `0x0C` | `uint32_t` | `scratch_bytes` | 片外 `SCRATCH_ARENA` 所需字节数（全部驻留片上时为 `0`） |
| `0x10` | `uint32_t` | `blob_header_off` | `NpuCmdStreamBlobHeaderV2` 在常量数据块中的 8 字节对齐起始偏移 |
| `0x14` | `uint32_t` | `num_cmds` | 64 位硬件命令字总数 |
| `0x18` | `uint32_t` | `num_relocs` | `NpuCmdReloc` 重定位条目总数 |
| `0x1C` | `uint32_t` | `flags` | 编译标志位：`bit 0` 为 `kV2FlagUnifiedSram`，`bit 1` 为 `kV2FlagRhsTilePacked` |

**2. 常量数据块拼接布局与 `NpuCmdStreamBlobHeaderV2`（32 字节）**

常量数据块前半段按 16 字节（或 4 字节）对齐依次存放各层的预重排权重、INT32 偏置、逐通道 Q31 乘数、移位数组及 256 项 Softmax 查找表；在偏移 `blob_header_off`（8 字节对齐）处顺序拼接三个尾段：

```text
+-------------------------------------------------------------------+
| [0x0000 .. blob_header_off)                                       |
|   各层预重排 RHS 权重、INT32 偏置、Q31 乘数/移位数组、Softmax LUT   |
+-------------------------------------------------------------------+ <- blob_header_off (8B 对齐)
| NpuCmdStreamBlobHeaderV2 (32 字节)                                |
|   magic | version | num_layers | num_cmds | num_relocs |          |
|   reloc_off (=32) | cmd_off (=align8(32 + 8*num_relocs)) |        |
|   scratch_bytes                                                   |
+-------------------------------------------------------------------+ <- + reloc_off
| NpuCmdReloc[num_relocs] (每项 8 字节)                              |
|   uint16_t cmd_idx | uint8_t target_kind | uint8_t reserved |     |
|   uint32_t offset                                                 |
+-------------------------------------------------------------------+ <- + cmd_off (8B 对齐)
| uint64_t cmd_words[num_cmds] (每条 8 字节，含末尾 DSA_CMD_OP_END)   |
+-------------------------------------------------------------------+
```

**3. `NpuCmdReloc` 重定位目标类型定义**

| `target_kind` | 常量名称 | 生效时机 | 地址计算规则 |
|---:|---|---|---|
| `0` | `RELOC_GRAPH_IN` / `kRelocGraphIn` | `Eval`（输入地址变化时） | `eval_input_addr + offset` |
| `1` | `RELOC_GRAPH_OUT` / `kRelocGraphOut` | `Eval`（输出地址变化时） | `eval_output_addr + offset` |
| `2` | `RELOC_WEIGHTS_BLOB` / `kRelocWeightsBlob` | `PrepareV2` 一次性修补 | `const_blob_base + offset` |
| `3` | `RELOC_SCRATCH_ARENA` / `kRelocScratchArena` | `PrepareV2` 一次性修补 | `scratch_arena_base + offset` |
