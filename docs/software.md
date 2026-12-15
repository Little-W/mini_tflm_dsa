# 软件驱动与 NPUC v2 离线编译体系

本工程的软件体系由底层 NPU 寄存器与命令流驱动、TensorFlow Lite for Microcontrollers（TFLM）单个自定义算子与 Fast-Invoke 快速调用运行时，以及 NPUC v2 离线预计算编译器三部分组成。离线编译器在宿主机侧预先完成统一 64 KiB 共享 SRAM 动态分区、片上与片外张量放置、通用矩阵乘法（GEMM）分块参数求解、权重重排、量化参数换算以及 64 位硬件命令流编码；片上 RV32IM 微控制器在模型准备阶段仅需一次性拷贝预先生成的命令流并修补静态重定位地址，在多样本推理阶段则可通过 Fast-Invoke 快速路径直接触发硬件命令流取指引擎，以单次 CPU 提交完成整网计算。

关于离线编译器内部数据结构与自定义算子参数推导的专题说明，请参阅以下两篇专题文档：

- [离线编译器设计](sw_compiler_design.md)：详述 NPUC v2 编译前端、图级内存放置算法、延迟感知分块求解与二进制拼接生成。
- [自定义算子编译与参数计算](sw_custom_op_and_param_calc.md)：详述各算子寄存器映射、逐通道量化乘数推导、F1-A 写回融合参数编码与 Softmax 查找表构造。
- 底层驱动接口与寄存器位域详表分别见 [底层驱动与命令流运行时指南](../drivers/README.md) 与 [NPU AXI-Lite 寄存器映射](../drivers/registers_v2.md)。

## 软件栈四层架构与模块职责

片上软件栈位于 `drivers/` 目录，自底向上划分为 MMIO 寄存器与中断层、共享存储与算子调度层、Plan C 64 位命令流层以及 TFLM 单算子运行时层，整体层次结构与 Fast-Invoke 执行流如下图所示。

![软件分层架构与 TFLM Fast-Invoke 快速推理调用链](figures/sw_stack_and_fast_invoke.png)

| 软件层次 | 源码文件 | 主要职责 | 关键接口与常量 |
|---|---|---|---|
| MMIO 寄存器与中断层 | `drivers/dsa_accel.h`、`drivers/dsa_accel.c` | AXI-Lite 内存映射寄存器读写、矩阵乘法同步与异步驱动、PicoRV32 中断号 3 控制、RISC-V 内存屏障 | `DSA_MMIO_BASE`（`0x1000_0000`）、`dsa_reg_write`、`dsa_reg_read`、`dsa_matmul_execute`、`dsa_irq_enable` |
| 共享存储与分块调度层 | `drivers/dsa_memory.h`、`drivers/dsa_memory_schedule.h`、`drivers/gempact_tiling.h` | 查询统一 64 KiB SRAM 容量、动态配置三路存储体分区、管理 RAW32 部分和策略、计算 ABI 2 工作组参数 | `NPU_REG_IA_BANKS`（`0x108`）、`NPU_REG_SHARED_SCRATCH_BANKS`（`0x118`）、`dsa_set_ps_force_raw`、`dsa_schedule_memory_plan`、`gempact_plan_tiling` |
| 算子与 Plan C 命令流层 | `drivers/dsa_cmd_stream.h`、`drivers/dsa_conv.h`、`drivers/dsa_vector.h`、`drivers/dsa_prepared.h` | 64 位硬件命令字编码与原地修补、跨层动态重分区指令发射、F1-A 融合配置、命令流提交与轮询 | `dsa_cmd_encode`、`dsa_cmd_builder_t`、`dsa_cmd_patch_data`、`dsa_cmd_builder_emit_sram_scratch_banks`、`dsa_cmd_stream_execute` |
| TFLM 单算子运行时层 | `drivers/tflm/npu_cmd_stream_op.h`、`drivers/tflm/npu_cmd_stream_op.cc` | 注册单个 `NPU_CMD_STREAM` 自定义算子、`PrepareV2` 零片上编译重定位加载、Fast-Invoke 句柄绑定与快速触发 | `Register_NPU_CMD_STREAM`、`TryInitFastInvoke`、`FastInvoke`、`PatchAddressesIfChanged` |

## 物理地址空间映射与共享 SRAM 动态分区

SoC 为处理器与 NPU 构建统一的 32 位物理地址空间，其中片上 64 KiB 统一物理 SRAM 池（默认由 8 个 8 KiB 存储体组成）被划分为三个可按层动态调整的区域，并通过 `rtl/axi_top/npu_local_sram_router.sv` 将顶部片上共享暂存区映射至 `0xF000_0000` 起始地址窗口。命令字结构与地址空间映射关系如下图所示。

![Plan C 64 位命令字结构与 SoC/NPU 物理地址空间映射](figures/cmd_word_and_addr_map.png)

### SoC 与 NPU 物理地址空间示例

| 物理地址范围 | 容量与属性 | 访问主体 | 典型驻留内容与路由路径 |
|---|---|---|---|
| `0x0000_0000 – 0x00FF_FFFF` | 16 MiB，外部共享 DRAM | RV32IM CPU 与 NPU AXI4 主端口 | 固件指令与栈、TFLM `g_tensor_arena`（网络输入张量、网络输出张量、溢出暂存区）、只读权重常量块、8 字节对齐的 64 位命令流缓冲区 |
| `0x1000_0000 – 0x1000_01FF` | 512 B，NPU AXI-Lite MMIO | RV32IM CPU（`npu_axil_reg_if.sv`） | `0x000–0x070` 控制/状态/GEMM、`0x074–0x0FC` Conv/VCE/能力、`0x100–0x13C` 共享 SRAM 分区、`0x140–0x14C` QZO、`0x150–0x158` Plan C、`0x15C–0x16C` F1-A 融合 |
| `0x2000_0000 – 0x2000_00FF` | 256 B，SoC 外设窗口 | RV32IM CPU | UART 串口寄存器与仿真进度状态字（`kSocProgressAddr = 0x2000_000C`） |
| `0xF000_0000 – 0xF000_FFFF` | 最大 64 KiB，片上本地 SRAM 窗口 | 仅 NPU AXI4 主端口（`npu_local_sram_router.sv`） | 中间层激活张量乒乓缓冲区；地址在离线编译阶段固化，运行时不产生重定位条目 |

### 本地 SRAM 路由与跨层动态分区机制

`rtl/axi_top/npu_local_sram_router.sv` 不例化任何额外的独立存储阵列，而是将 NPU AXI4 主端口发出的事务按地址高效分流：

1. **快速边界判定**：路由器在 64 KiB 对齐优化模式下仅比较 `addr[31:16] == 16'hF000` 且 `addr[15:0] < local_limit_bytes_q`（该上限由 `NPU_REG_SHARED_SCRATCH_BYTES` 实时驱动）。命中本地窗口的读写请求被拦截至片上 128 位片上共享暂存区端口；未命中的请求以零气泡直接透传至外部 DRAM AXI4 总线。
2. **64 位与 128 位位宽桥接**：路由器内置 8 项顺序写队列（`WR_Q_DEPTH = 8`）与 8 项顺序读队列（`RD_Q_DEPTH = 8`），支持最多 8 笔在途事务。读路径按字地址最低位 `sram_raddr[0]` 从 128 位字中截取高 64 位或低 64 位返回；写路径将 64 位写数据复制至 128 位总线两侧，并依据 `wr_w_beat_addr[0]` 生成 `{s_axi_wstrb, 8'h00}` 或 `{8'h00, s_axi_wstrb}` 字节写掩码。
3. **三路存储体动态划分**：在 8 × 8 KiB 配置下，寄存器 `NPU_REG_SHARED_SCRATCH_BANKS`（`0x118`）可将顶部 0 至 6 个存储体划拨给 `0xF000_0000` 片上共享暂存区（复位默认 6 个存储体，即 `0xF000_0000–0xF000_BFFF` 共 48 KiB），`NPU_REG_IA_BANKS`（`0x108`）配置底部输入激活存储体数，剩余至少 1 个存储体自动划归部分和数据池。跨层调整分区时，命令流先执行 `WAIT_IDLE` 排空数据通路，再改写 `0x118` 与 `0x108`。

## Plan C 64 位命令流编码与硬件提交流程

`drivers/dsa_cmd_stream.h` 定义了面向硬件命令流提取器（`rtl/axi_top/npu_cmd_fetcher.sv`）的 64 位定长指令格式。每条命令字的高 2 位（`[63:62]`）编码操作码，第 `[61:44]` 位固定置零，第 `[43:32]` 位编码 12 位寄存器字节偏移，低 32 位（`[31:0]`）存放写入寄存器的 32 位数值或突发预取条数。

| 操作码 | 常量名称 | 字段语义 | 硬件执行行为 |
|---:|---|---|---|
| `0` | `DSA_CMD_OP_WRITE_REG` | `[43:32]` 为寄存器偏移，`[31:0]` 为写入值 | 经内部写端口向指定 NPU 寄存器写入 32 位配置字；当写入 `NPU_REG_CTRL`（`0x000`）且 `START=1` 时启动该层计算，取指引擎自动暂停直至该层执行结束 |
| `1` | `DSA_CMD_OP_WAIT_IDLE` | 保留字段置零 | 等待当前计算引擎与数据通路全部排空并检查错误状态，用于跨层修改共享 SRAM 分区之前 |
| `2` | `DSA_CMD_OP_END` | 保留字段置零 | 标志整条命令流结束，硬件置位 `CMD_STATUS.DONE` 并可触发完成中断 |
| `3` | `DSA_CMD_OP_BURST_NEXT` | `[7:0]` 为后续连续命令条数 `count` | 指示取指引擎通过单次 AXI4 突发事务连续预取后续 `count` 条 64 位命令字，减少逐条取指的握手开销 |

### 64 位十六进制命令字编码实例

结合编码函数 `dsa_cmd_encode(op, reg_offset, reg_data)`，一段典型的跨层重分区并启动硬件 Conv2D（输出驻留片上本地 SRAM `0xF000_0000`）的命令序列对应如下 64 位十六进制机器字：

| 序号 | 助记符与参数 | `op` | `reg_offset` | `reg_data` | 64 位十六进制编码 |
|---:|---|---:|---:|---:|---|
| 0 | `WAIT_IDLE` | `1` | `0x000` | `0x0000_0000` | `0x4000_0000_0000_0000` |
| 1 | `WRITE_REG(SHARED_SCRATCH_BANKS, 4)` | `0` | `0x118` | `0x0000_0004` | `0x0000_0118_0000_0004` |
| 2 | `WRITE_REG(IA_BANKS, 1)` | `0` | `0x108` | `0x0000_0001` | `0x0000_0108_0000_0001` |
| 3 | `BURST_NEXT(count = 37)` | `3` | `0x000` | `0x0000_0025` | `0xC000_0000_0000_0025` |
| 4 | `WRITE_REG(DST_BASE, 0xF000_0000)` | `0` | `0x018` | `0xF000_0000` | `0x0000_0018_F000_0000` |
| ... | （其余 35 条维度、步长、量化与工作组寄存器写命令） | `0` | `0x010..0x120` | 层参数 | 逐条按偏移与数据编码 |
| 40 | `WRITE_REG(CTRL, START\|16B_IA\|PER_CH\|IRQ\|CONV\|RHS_PACKED)` | `0` | `0x000` | `0x0000_0457` | `0x0000_0000_0000_0457` |
| 41 | `END` | `2` | `0x000` | `0x0000_0000` | `0x8000_0000_0000_0000` |

### 命令流提交与突发取指时序

`dsa_cmd_stream_execute(const uint64_t *cmds, uint32_t count)` 完成命令流到硬件的完整提交：首先校验 `cmds` 非空、8 字节对齐且 `1 <= count <= 65535`，确认 `NPU_REG_CMD_STATUS`（`0x158`）的 `BUSY` 位为 0 后，向 `NPU_REG_CMD_BASE_ADDR`（`0x150`）写入命令流物理基址并写 1 清除旧的 `DONE` 标志；随后执行 `dsa_cmd_barrier()`（在 RISC-V 平台上编译为 `fence iorw, iorw`），保证内存中所有已修补的命令字在硬件取指前对 AXI4 总线可见；接着向 `NPU_REG_CMD_CTRL`（`0x154`）写入 `NPU_CMD_CTRL_START | (count << 16)` 启动硬件突发取指，并轮询 `NPU_REG_CMD_STATUS.DONE` 直至完成，最后再次执行内存屏障、清除 `DONE` 并返回错误码字段 `(status & NPU_CMD_STATUS_ERR_MASK) >> 3`。Fast-Invoke 零修补提交与 Plan C 突发取指的协同执行时序如下图所示。

![Fast-Invoke 零修补提交与 Plan C 突发取指执行时序](figures/fast_invoke_cmd_burst_timing.png)

## TFLM 单算子封装与 Fast-Invoke 快速推理机制

部署模型存放于 `drivers/tflm/models/`，清单由 `registry.json` 统一维护。常用模型切换、构建与仿真命令如下：

```bash
make model-list
make model-select MODEL=<名称>
make model-build
make vcs-tflm
```

### 单个 `NPU_CMD_STREAM` 自定义算子与 `PrepareV2` 重定位表缓存

为消除逐层返回主机处理器解释器调度所带来的控制开销，整张神经网络被封装为单个标准 TFLM 自定义算子 `NPU_CMD_STREAM`，实现位于 `drivers/tflm/npu_cmd_stream_op.h` 与 `drivers/tflm/npu_cmd_stream_op.cc`，通过 `Register_NPU_CMD_STREAM()` 注册 `Init`、`Prepare` 与 `Eval` 回调。该算子在 FlatBuffer 中绑定两个输入张量（输入 0 为网络输入激活，输入 1 为只读常量数据块）与一个输出张量（输出 0 为网络输出激活），算子 `custom_initial_data` 携带计划头。

`Prepare` 阶段校验 `dsa_cmd_stream_supported()` 与魔数 `0x4E505543`（`"NPUC"`）后，按版本号进入 `PrepareV2()`（`version == 2`）快速路径，片上微控制器不执行任何分块搜索、权重重排、量化乘数计算或命令流拼接：

1. **持久缓冲区分配与一次性命令拷贝**：校验 32 字节 `NpuCmdStreamPlanHeaderV2` 与常量数据块偏移 `blob_header_off` 处的 32 字节 `NpuCmdStreamBlobHeaderV2` 一致性。若 `bhdr.scratch_bytes > 0`，向 TFLM 持久化缓冲区申请 64 字节对齐的片外暂存区 `scratch_base`（若中间激活全部驻留 `0xF000_0000` 本地 SRAM 则为 `0`）；随后申请 8 字节对齐的持久化命令流缓冲区，通过一次 `memcpy` 将 `uint64_t cmd_words[num_cmds]` 拷贝至可写内存。
2. **重定位表分类修补与缓存**：遍历紧凑重定位表 `NpuCmdReloc[num_relocs]`，根据 `target_kind` 分流处理：
   - `kRelocWeightsBlob`（`2`）与 `kRelocScratchArena`（`3`）：在 `PrepareV2()` 期间直接调用 `dsa_cmd_patch_data()` 一次性静态修补命令字低 32 位为 `blob_base + offset` 或 `scratch_base + offset`；
   - `kRelocGraphIn`（`0`）与 `kRelocGraphOut`（`1`）：登记至持久化结构体 `OpData` 的 `in_patches[]` 与 `out_patches[]` 数组（上限各为 `kMaxPatchSites = 8` 项）；
   - 片上本地 SRAM 地址（`0xF000_0000 + offset`）已在离线编译期固化，不生成重定位项。
3. **张量指针与全局句柄缓存**：调用 `micro::GetEvalInput(context, node, 0)` 与 `micro::GetEvalOutput(context, node, 0)` 缓存运行时张量句柄至 `OpData`，并在返回前记录文件作用域全局指针 `g_last_prepared_op_data = data`。

### Fast-Invoke 零重复拷贝快速触发路径与 18,741 周期实测机理

在标准 TFLM 推理流程中，每次调用 `interpreter.Invoke()` 都需要经过子图循环、算子列表遍历、上下文指针切换与虚函数分发，在无指令缓存或小缓存的 RV32IM 处理器上会产生较大的软件控制开销。`drivers/tflm/npu_cmd_stream_op.cc` 提供的 `TryInitFastInvoke()` 与 `FastInvoke()` 通过两步机制消除这部分开销：

1. **安全前提校验与初始地址预修补（`TryInitFastInvoke`）**：在 `interpreter.AllocateTensors()` 之后调用 `TryInitFastInvoke(model, &fast_invoke)`。该函数遍历 FlatBuffer 模型元数据，严格验证 `model->subgraphs()->size() == 1`、`sg->operators()->size() == 1`、`opcode->builtin_code() == BuiltinOperator_CUSTOM` 且 `custom_code == "NPU_CMD_STREAM"`，随后检查 `g_last_prepared_op_data` 及其缓存指针非空，并**提前执行一次 `PatchAddressesIfChanged(data)`**，将首个输入输出张量物理地址写入命令流并更新 `last_in_addr` 与 `last_out_addr`，最后绑定句柄返回 `true`。若任意校验不满足则返回 `false`，调用方自动回退至 `interpreter.Invoke()`。
2. **多样本零修补零拷贝触发（`FastInvoke`）**：在多样本连续推理中，TFLM Tensor Arena 为网络输入与输出分配的物理地址保持恒定，应用层仅将新样本字节拷贝到同一输入缓冲区。调用 `FastInvoke(fast_invoke)` 直接内联进入 `EvalOpData(data)`：
   - 完全跳过 `MicroInterpreter::Invoke()` 的图与节点调度框架；
   - 在 `PatchAddressesIfChanged(data)` 中，检测到 `in_addr == data->last_in_addr` 且 `out_addr == data->last_out_addr`，直接跳过全部输入输出修补循环，实现**零命令字拷贝、零地址重修补**；
   - 直接调用 `dsa_cmd_stream_execute(data->cmds, data->cmd_count)` 写入 `CMD_BASE_ADDR` 与 `CMD_CTRL`，由硬件突发取指器接管整网执行。

凭借上述准备期静态重定位、片上本地 SRAM 中间激活驻留以及 Fast-Invoke 零修补触发路径，MNIST CNN 多样本推理在片上 SoC 仿真中的单次调用周期降至 **18,741 周期**（完整包含 CPU 启动提交、全部卷积/池化/全连接/Softmax 硬件计算及轮询完成等待）。

### 完整端到端代码调用链

以 `veri/soc_csrc/tflm_mnist_cnn_cmd_stream_soc_main.cc` 为例，从上电入口到硬件执行的完整函数调用链如下：

```text
main()                                        [tflm_mnist_cnn_cmd_stream_soc_main.cc]
 └─ RunMnistCnnCmdStreamTest()
     ├─ tflite::GetModel(g_mnist_cnn_cmd_stream_model_data)
     ├─ resolver.AddCustom("NPU_CMD_STREAM", Register_NPU_CMD_STREAM())
     ├─ interpreter.AllocateTensors()
     │   └─ Prepare()                         [drivers/tflm/npu_cmd_stream_op.cc]
     │       └─ PrepareV2()                   校验 PlanHeaderV2/BlobHeaderV2，一次性 memcpy 命令流，
     │           ├─ dsa_cmd_patch_data()      静态修补 kRelocWeightsBlob / kRelocScratchArena
     │           ├─ AddPatch()                登记 kRelocGraphIn / kRelocGraphOut 至 OpData
     │           └─ g_last_prepared_op_data = data
     ├─ TryInitFastInvoke(model, &fast_invoke)
     │   └─ PatchAddressesIfChanged(data)     预修补初始输入输出地址，锁定 last_in_addr / last_out_addr
     └─ for (sample = 0; sample < kRunSampleCount; ++sample)
         ├─ memcpy(input->data.int8, g_mnist_cnn_test_images[sample], 784)
         ├─ invoke_start = soc_get_cycle()
         ├─ FastInvoke(fast_invoke)           绕过 MicroInterpreter::Invoke()
         │   └─ EvalOpData(op_data)
         │       ├─ PatchAddressesIfChanged() 地址命中（in_addr == last_in_addr），零修补返回
         │       └─ dsa_cmd_stream_execute()  [drivers/dsa_cmd_stream.h]
         │           ├─ dsa_reg_write(NPU_REG_CMD_BASE_ADDR, base)
         │           ├─ dsa_reg_write(NPU_REG_CMD_STATUS, NPU_CMD_STATUS_DONE)
         │           ├─ fence iorw, iorw      保证命令缓冲区对 AXI4 可见
         │           ├─ dsa_reg_write(NPU_REG_CMD_CTRL, START | (count << 16))
         │           └─ while (!(dsa_reg_read(NPU_REG_CMD_STATUS) & DONE)) {}
         └─ cycles = soc_get_cycle() - invoke_start   // 实测 18,741 周期/样本
```

## NPUC v2 离线预计算编译器与二进制拼接格式

NPUC v2 离线编译器实现在 `scripts/models/npuc_compiler.py`，配合模型打包脚本将网络中间表示列表（`List[LayerIR]`）直接编译为只读常量数据块与 32 字节自定义选项头，整体离线编译与运行时重定位数据流如下图所示。编译器的完整算法实现与参数推导详见 [离线编译器设计](sw_compiler_design.md) 与 [自定义算子编译与参数计算](sw_custom_op_and_param_calc.md)。

![NPUC v2 离线编译与命令流重定位流程](figures/npuc_v2_compiler_flow.png)

### 支持算子与硬件融合类型

| 算子类型常量 | 枚举值 | 执行引擎 | 单层寄存器写命令数 | 离线预处理内容 |
|---|---:|---|---:|---|
| `LAYER_CONV2D` | `1` | 16×16 脉动阵列与硬件图像转列 | `37` | 16×16 块状权重重排、逐通道 Q31 乘数与移位预计算、延迟感知分块与分区求解 |
| `LAYER_CONV_ADD_FUSED` | `7` | 脉动阵列与 F1-A 写回融合通路 | `44` | 在卷积预处理基础上编码 `0x15C–0x16C` 五个融合寄存器；后续非融合层前自动发射 `NPU_REG_FUSE_CTRL = 0` |
| `LAYER_FC` | `3` | 16×16 脉动阵列 | `26` | 16×16 块状权重重排、逐通道或逐张量 Q31 量化参数预计算、延迟感知分块与分区求解 |
| `LAYER_DWCONV2D` | `5` | VCE 向量引擎（`DSA_VECTOR_OP_DW_S8`） | `24` | 16 字节对齐权重、偏置、逐通道乘数与移位打包 |
| `LAYER_AVGPOOL2D` | `6` | VCE 向量引擎（`DSA_VECTOR_OP_AVGPOOL_S8`） | `24` | 空间几何、步长、膨胀率与填充参数编码 |
| `LAYER_MAXPOOL2D` | `2` | VCE 向量引擎（`DSA_VECTOR_OP_MAXPOOL_S8`） | `24` | 空间几何、步长、膨胀率与填充参数编码 |
| `LAYER_SOFTMAX` | `4` | VCE 向量引擎（`DSA_VECTOR_OP_SOFTMAX_S8`） | `6` | 按 gemmlowp 算法离线生成 256 项 Q0.31 指数查找表（`populate_softmax_vce_table`） |

### NPUC v2 模型二进制拼接格式

NPUC v2 通过两个 32 字节小端结构体建立 TFLM 自定义选项与常量数据块尾部命令流之间的索引关系，结构体尺寸在 `drivers/tflm/npu_cmd_stream_op.h` 中由 `static_assert` 严格约束。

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

常量数据块前半段按 16 字节（Softmax 查找表按 4 字节）对齐依次存放各层的预重排权重、INT32 偏置、逐通道 Q31 乘数、移位数组及 256 项 Softmax 查找表；在偏移 `blob_header_off`（8 字节对齐）处顺序拼接三个尾段：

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
| `0` | `RELOC_GRAPH_IN` / `kRelocGraphIn` | `TryInitFastInvoke` 预修补，及输入地址变化时 | `eval_input_addr + offset` |
| `1` | `RELOC_GRAPH_OUT` / `kRelocGraphOut` | `TryInitFastInvoke` 预修补，及输出地址变化时 | `eval_output_addr + offset` |
| `2` | `RELOC_WEIGHTS_BLOB` / `kRelocWeightsBlob` | `PrepareV2` 一次性静态修补 | `const_blob_base + offset` |
| `3` | `RELOC_SCRATCH_ARENA` / `kRelocScratchArena` | `PrepareV2` 一次性静态修补 | `scratch_arena_base + offset` |
