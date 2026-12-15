# 自定义算子编译与参数计算设计

本文档面向异构 RV32IM 与 NPU 片上系统（SoC）软件栈，系统阐述神经网络计算图离线编译为单一自定义算子（`NPU_CMD_STREAM`）的二进制封装协议、TFLM（TensorFlow Lite for Microcontrollers）运行时注册与地址重定位机制，以及矩阵分块、硬件图像转列（`im2col`）、定点重量化、向量计算引擎（VCE）与 Softmax 算子的参数计算模型。文档中所有数据结构、寄存器偏移量、公式与算例均严格对照以下真实源码文件：

- 离线编译器与打包脚本：`scripts/models/npuc_compiler.py`、`scripts/models/pack_mnist_cnn_cmd_stream.py`
- TFLM 自定义算子运行时：`drivers/tflm/npu_cmd_stream_op.h`、`drivers/tflm/npu_cmd_stream_op.cc`
- 分块求解器与硬件驱动：`drivers/gempact_tiling.h`、`drivers/dsa_conv.h`、`drivers/dsa_conv_impl.h`、`drivers/dsa_vector.h`、`drivers/dsa_vector_impl.h`、`drivers/dsa_softmax.h`、`drivers/dsa_cmd_stream.h`
- 硬件重量化、图像转列与 Softmax 实现：`rtl/npu/writeback/requant/vec_requant.sv`、`rtl/npu/writeback/requant/requant_pkg.sv`、`rtl/npu/writeback/requant/requant_shift_pipeline.sv`、`rtl/npu/conv/im2col/conv_im2col_frontend.sv`、`rtl/npu/vector/vector_datapath.sv`

---

## 第一部分 自定义算子编译与运行时重定位机制

### 1.1 计算图单算子打包架构与 FlatBuffer 二进制格式

在标准的 TFLM 逐层调度模式下，RISC-V 处理器需要在每一层算子执行前后反复介入解释器分发、张量指针解析、分块参数求解以及内存映射寄存器（MMIO）配置。为消除逐层调度开销并降低片上软件栈复杂度，离线编译器将整张支持硬件加速的量化计算图合并为单一的 `NPU_CMD_STREAM` 自定义算子，并输出符合 TFLite v3（文件标识 `TFL3`）规范的单算子 FlatBuffer 模型文件。

![自定义算子离线编译、FlatBuffer 二进制封装与 TFLM 运行时重定位流程](figures/sw_custom_op_reloc_flow.png)

如图 1 所示，`scripts/models/pack_mnist_cnn_cmd_stream.py` 中的 `build_single_op_tflite()` 函数构造的单算子 FlatBuffer 包含 1 个子图（`main`）、1 个自定义操作码条目、4 个缓冲区条目以及 3 个张量条目，其拓扑映射关系如下表所示。

| FlatBuffer 对象 | 索引 / 字段名 | 类型与对齐要求 | 实际语义与用途 |
| :--- | :--- | :--- | :--- |
| `OperatorCode` | `opcode_index = 0` | `builtin_code = 32` (`CUSTOM`) | `custom_code = "NPU_CMD_STREAM"`，版本号 `version = 1` |
| `Buffer[0]` | 空缓冲区 | `0 B` | TFLite 规范保留的空缓冲区 |
| `Buffer[1]` | 图输入缓冲区 | `0 B`（运行时分配） | 对应 `Tensor[0]`（`input`，`INT8`），由 Tensor Arena 动态分配 |
| `Buffer[2]` | 常量二进制池 | `16 B` 对齐字节向量 | 对应 `Tensor[1]`（`npu_const_blob`，`UINT8`），存放权重、参数、重定位表与命令流 |
| `Buffer[3]` | 图输出缓冲区 | `0 B`（运行时分配） | 对应 `Tensor[2]`（`output`，`INT8`），由 Tensor Arena 动态分配 |
| `Operator[0]` | `inputs = [0, 1]`，`outputs = [2]` | `custom_options_format = 0` | 算子自定义选项字段 `custom_options` 存放 32 字节的 `NpuCmdStreamPlanHeaderV2` |

离线编译器支持 NPUC v1 与 NPUC v2 两种二进制计划格式，两者共享前 16 字节前缀 `NpuCmdStreamPlanHeader`，以便运行时通过 `version` 字段区分加载路径：

1. **NPUC v1 格式（`version = 1`，片上动态准备路径）**：`custom_options` 由 16 字节 `NpuCmdStreamPlanHeader` 与 `num_layers` 个定长 92 字节 `NpuCmdStreamLayerDesc` 顺序拼接而成；`npu_const_blob` 仅包含原始权重、偏置与浮点缩放因子数组。该格式在片上 `Prepare()` 阶段由 RV32IM 执行逐层量化参数计算、权重重排与命令流拼接。
2. **NPUC v2 格式（`version = 2`，离线全静态编译路径）**：`custom_options` 固定为 32 字节的 `NpuCmdStreamPlanHeaderV2`，而全部预打包权重、整型偏置、逐通道 Q31 量化参数、Softmax 查找表、32 字节尾部头 `NpuCmdStreamBlobHeaderV2`、重定位表 `NpuCmdReloc[]` 以及 64 位硬件命令流 `uint64_t cmd_words[]` 均封装在 `npu_const_blob` 内部。

`drivers/tflm/npu_cmd_stream_op.h` 通过 `static_assert` 严格锁定了 NPUC v2 三个二进制结构体的字节布局与尺寸（均为小端序）：

| 结构体名称与总尺寸 | 字节偏移 | 字段名与类型 | 语义说明 |
| :--- | :--- | :--- | :--- |
| `NpuCmdStreamPlanHeaderV2`（32 B，位于 `custom_options`） | `0x00`–`0x0F` | `magic`, `version`, `num_layers`, `scratch_bytes` (`u32×4`) | 魔数固定为 `0x4E505543`（`"NPUC"`）；`version = 2`；`scratch_bytes` 为所需片外回退区字节数 |
| `NpuCmdStreamPlanHeaderV2` | `0x10`–`0x1F` | `blob_header_off`, `num_cmds`, `num_relocs`, `flags` (`u32×4`) | `blob_header_off` 指向 `npu_const_blob` 中 `NpuCmdStreamBlobHeaderV2` 的起始字节偏移；`flags` 含 `bit0 = UNIFIED_SRAM` 与 `bit1 = RHS_TILE_PACKED` |
| `NpuCmdStreamBlobHeaderV2`（32 B，位于 `blob + blob_header_off`） | `0x00`–`0x1F` | `magic`, `version`, `num_layers`, `num_cmds`, `num_relocs`, `reloc_off`, `cmd_off`, `scratch_bytes` (`u32×8`) | `reloc_off` 与 `cmd_off` 均以 `v2_base = blob + blob_header_off` 为基准；编译器固定将 `reloc_off` 设为 `32`，并将 `cmd_off` 设为 `align_up(32 + num_relocs * 8, 8)` |
| `NpuCmdReloc`（8 B，位于 `v2_base + reloc_off`） | `0x00`–`0x07` | `cmd_idx` (`u16`), `target_kind` (`u8`), `reserved` (`u8`), `offset` (`u32`) | 指定待修补的 64 位命令字下标、目标基址类别以及相对该基址的字节偏移 |

位于 `v2_base + cmd_off` 的 64 位硬件命令字（Plan C 命令流）遵循 `drivers/dsa_cmd_stream.h` 中 `dsa_cmd_encode()` 的位域编码规范：

$$\text{cmd\_word}[63:0] = \bigl((\text{op} \ \& \ \text{0x3}) \ll 62\bigr) \;\big|\; \bigl((\text{reg\_offset} \ \& \ \text{0xFFF}) \ll 32\bigr) \;\big|\; (\text{reg\_data} \ \& \ \text{0xFFFFFFFF})$$

其中高 2 位 `op` 定义了 4 种硬件命令操作码：`0` 为 `DSA_CMD_OP_WRITE_REG`（向偏移 `reg_offset` 的寄存器写入 32 位数据 `reg_data`），`1` 为 `DSA_CMD_OP_WAIT_IDLE`，`2` 为 `DSA_CMD_OP_END`（命令流终止），`3` 为 `DSA_CMD_OP_BURST_NEXT`（指示硬件命令预取器 `npu_cmd_fetcher` 以突发模式连续预取后续 `reg_data[7:0]` 条寄存器写命令）。由于前一层写入 `NPU_REG_CTRL` 启动位后，硬件预取器会自动进入等待状态直至 NPU 计算阵列与 AXI 总线空闲，因此 `npuc_compiler.py` 在相邻算子之间无需插入 `WAIT_IDLE` 命令，而是直接将 `NPU_REG_SHARED_SCRATCH_BANKS` 等前缀切换寄存器折叠进下一层的 `BURST_NEXT` 突发块中。

### 1.2 TFLM 运行时注册、Prepare 阶段地址绑定与重定位修补

`drivers/tflm/npu_cmd_stream_op.cc` 实现了标准的 TFLM 自定义算子生命周期回调接口。应用程序在初始化解释器之前调用 `Register_NPU_CMD_STREAM()`，将静态 `TFLMRegistration` 结构体（绑定 `Init`、`Prepare` 与 `Eval` 三个函数指针）以 `"NPU_CMD_STREAM"` 名称注册到算子解析器中。

#### Init 阶段：持久状态分配

当解释器加载子图节点时，`Init()` 调用 `context->AllocatePersistentBuffer(context, sizeof(OpData))` 在 Tensor Arena 持久区中分配并清零 `OpData` 实例。`OpData` 维护了运行时全部控制状态：

- `uint64_t* cmds` 与 `uint32_t cmd_count`：指向 Tensor Arena 持久区中 8 字节对齐的可写命令流副本及其命令字总数。
- `PatchSite in_patches[8]`、`out_patches[8]` 与对应计数器：记录需要在推理期动态修补图输入基址和图输出基址的命令字下标与字节偏移（`kMaxPatchSites = 8`）。
- `uint32_t last_in_addr` 与 `uint32_t last_out_addr`：缓存上一次修补生效的图输入与图输出 32 位总线地址。
- `const TfLiteEvalTensor* eval_input` 与 `TfLiteEvalTensor* eval_output`：缓存 TFLM 运行时评估张量描述符指针，避免在 `Eval` 阶段重复查询节点输入输出表。

#### PrepareV2 阶段：零规划加载与四类重定位分派

进入 `Prepare()` 后，运行时首先通过 `dsa_cmd_stream_supported()` 确认硬件命令流引擎就绪，随后读取 `custom_initial_data` 中的 16 字节公共头并获取 `Input[1]`（`npu_const_blob`）的只读基址 `blob` 与长度 `blob_size`。当检测到 `hdr.version == 2` 时，控制权转入 `PrepareV2()`，按以下四个步骤完成静态绑定：

1. **双头边界校验**：拷贝并核对 `NpuCmdStreamPlanHeaderV2` 与 `NpuCmdStreamBlobHeaderV2` 的魔数、版本号、命令数及重定位条目数，同时校验 `reloc_off` 与 `cmd_off` 不越界。
2. **持久缓冲区分配与命令流拷贝**：若 `bhdr.scratch_bytes > 0`，向 Tensor Arena 申请 `scratch_bytes + 64` 字节并向上对齐至 64 字节得到片外回退区基址 `scratch_base`；随后申请 `cmd_bytes + 8` 字节并向上对齐至 8 字节得到 `data->cmds`，通过单次 `memcpy` 将只读常量池中的预编译命令流复制到可写内存中。
3. **四类 `NpuCmdReloc` 重定位修补**：遍历全部 `bhdr.num_relocs` 条重定位记录，依据 `target_kind` 执行静态原位修补或动态站点登记：
   - `kRelocWeightsBlob (2)`：调用 `dsa_cmd_patch_data(data->cmds, r.cmd_idx, blob_base + r.offset)`，将命令字低 32 位替换为权重、偏置、量化参数或 Softmax 查找表在当前内存空间的绝对总线地址。
   - `kRelocScratchArena (3)`：调用 `dsa_cmd_patch_data(data->cmds, r.cmd_idx, scratch_base + r.offset)`，绑定溢出到片外 Tensor Arena 的中间特征图地址。
   - `kRelocGraphIn (0)` 与 `kRelocGraphOut (1)`：由于 `Prepare()` 执行期间 Tensor Arena 尚未最终锁定输入输出张量的非持久地址，运行时调用 `AddPatch()` 将 `(r.cmd_idx, r.offset)` 分别记入 `data->in_patches` 与 `data->out_patches`，延后至首次地址绑定或推理期修补。
   - **片上共享暂存区（Scratchpad）静态免重定位机制**：对于由离线编译器分配至 64 KiB 片上共享暂存区的中间特征图，其地址 `0xF000_0000 + offset` 在硬件地址空间中固定不变，因此 `npuc_compiler.py` 直接将绝对地址写入命令字且不生成任何重定位表项。
4. **评估张量缓存与全局句柄记录**：调用 `micro::GetEvalInput(context, node, 0)` 与 `micro::GetEvalOutput(context, node, 0)` 缓存评估张量指针，并将全局静态指针 `g_last_prepared_op_data` 指向当前 `OpData`。

### 1.3 Eval 阶段与 Fast-Invoke 快速路径状态机及缓存机制

在嵌入式单模型推理场景中，常规调用 `MicroInterpreter::Invoke()` 每次均会遍历子图算子列表并执行上下文切换检查。为进一步压低 CPU 端固定开销，`drivers/tflm/npu_cmd_stream_op.cc` 提供了 `TryInitFastInvoke()` 与 `FastInvoke()` 快速调用接口：

1. **快速路径资格校验（`TryInitFastInvoke`）**：依次验证 FlatBuffer 模型仅包含 1 个子图、子图 0 仅包含 1 个算子、该算子的 `builtin_code` 为 `BuiltinOperator_CUSTOM` 且 `custom_code` 严格等于 `"NPU_CMD_STREAM"`，并且 `g_last_prepared_op_data` 及其 `cmds`、`eval_input`、`eval_output` 均非空。任意条件不满足时返回 `false`，调用方安全回退至标准 `interpreter.Invoke()`。
2. **预热修补（Pre-warming Patch）**：校验通过后，若 `eval_input->data.raw` 与 `eval_output->data.raw` 已由 `AllocateTensors()` 分配完毕，`TryInitFastInvoke()` 立即调用一次 `PatchAddressesIfChanged(data)` 完成首次地址绑定与缓存填充，并将 `handle->op_data` 绑定为 `data`。
3. **双地址缓存状态机（`PatchAddressesIfChanged`）**：无论是标准 `Eval()` 还是快速路径 `FastInvoke()`，最终均进入内联函数 `EvalOpData(data)`。该函数首先读取当前输入输出缓冲区的 32 位地址 `in_addr` 与 `out_addr`，并与缓存值 `last_in_addr`、`last_out_addr` 逐一比对：
   - **缓存命中态（`in_addr == last_in_addr && out_addr == last_out_addr`）**：直接跳过修补循环，不产生任何对命令流内存的写操作，立即调用 `dsa_cmd_stream_execute(data->cmds, data->cmd_count)` 触发硬件命令预取器执行整图。
   - **缓存未命中态（首次调用或用户切换了双缓冲输入输出地址）**：仅针对发生变化的通道遍历对应的 `in_patches[]` 或 `out_patches[]`，通过 `dsa_cmd_patch_data()` 原位更新命令字低 32 位并刷新缓存寄存器 `last_in_addr` 或 `last_out_addr`，随后启动硬件命令流执行。

### 1.4 MNIST CNN 完整编译打包与片上运行实例

以仓库中的量化模型 `drivers/tflm/models/mnist_cnn/mnist_cnn_int8.tflite` 为例，在默认硬件配置（64 KiB 统一片上 SRAM，划分为 8 个 8 KiB Bank；外部 AXI 读延迟 8 周期；启用权重 16×16 预打包）下运行 `scripts/models/pack_mnist_cnn_cmd_stream.py`，完整编译与运行过程如下。

#### 步骤一：计算图解析与 Reshape 消除

原始 `mnist_cnn_int8.tflite` 包含 8 个算子（2 层 Conv2D、2 层 MaxPool2D、1 个 Reshape、2 层 FullyConnected 与 1 层 Softmax），输入张量形状为 `[1, 28, 28, 1]`（缩放因子 $S_{\text{in}} = 0.0039215689$，零点 $Z_{\text{in}} = -128$），输出张量形状为 `[1, 10]`（$S_{\text{out}} = 0.00390625$，$Z_{\text{out}} = -128$）。`parse_tflite_graph()` 在扫描子图时直接跳过仅改变逻辑维度视图的 `BUILTIN_RESHAPE` 算子（将 `7×7×16` 展平为 `784`），生成 7 个连续的 `LayerIR`。

#### 步骤二：片上统一 SRAM 乒乓槽分配

6 条中间边的字节容量依次为：边 0（`L0 -> L1`）$28 \times 28 \times 8 = 6272\text{ B}$，边 1（`L1 -> L2`）$14 \times 14 \times 8 = 1568\text{ B}$，边 2（`L2 -> L3`）$14 \times 14 \times 16 = 3136\text{ B}$，边 3（`L3 -> L4`）$7 \times 7 \times 16 = 784\text{ B}$，边 4（`L4 -> L5`）$64\text{ B}$，边 5（`L5 -> L6`）$10\text{ B}$。按 64 字节对齐计算奇偶边最大值：

$$\text{even\_max} = \max(6272, 3136, 64) = 6272\text{ B}, \quad \text{odd\_max} = \max(1568, 784, 16) = 1568\text{ B}$$

$$\text{disjoint\_total} = \text{align\_up}(6272 + 1568, 64) = 7872\text{ B} \le 8192\text{ B}\;(\text{1 个 SRAM Bank})$$

因此，全部 6 条中间特征图均可无冲突地驻留在片上统一 SRAM 的第 0 个 Bank 中：偶数边固定放置于槽 A（`0xF000_0000`），奇数边固定放置于槽 B（`0xF000_1880`，即 `0xF000_0000 + 6272`）。各层所需 `scratch_banks` 均为 `1`，片外回退区 `offchip_scratch_bytes = 0`。

#### 步骤三：逐层静态规划与命令流生成结果

编译器对 7 层网络逐一求解最优数据流与分块参数，并在末尾追加 1 条 `DSA_CMD_OP_END` 命令字，最终生成 `189` 条 64 位命令字（共 `1512 B`）、`20` 条 8 字节重定位表项（共 `160 B`），以及总计 `56656 B` 的 `npu_const_blob` 和 `32 B` 的 `custom_options`。实测逐层编译摘要如下表所示。

| 层序号 | 层名称 | 输入位置 → 输出位置 | SRAM 分区（Scr/IA/PS） | 数据流与分块（Mode, $R/W$, $G_r/G_c$） | `ps_ctrl` | 命令字数 |
| :---: | :--- | :--- | :---: | :---: | :---: | :---: |
| 0 | `L0_conv3x3_1to8` | `GRAPH_IN` → `SRAM+0x0000` | `1 / 1 / 6`（768 行） | `IS`, `1/16`, `1/4` | `0x01` | 39 |
| 1 | `L1_maxpool2x2_14x14x8` | `SRAM+0x0000` → `SRAM+0x1880` | `1 / 0 / 0`（VCE） | `VCE`, `0/0`, `1/1` | `0x00` | 25 |
| 2 | `L2_conv3x3_8to16` | `SRAM+0x1880` → `SRAM+0x0000` | `1 / 1 / 6`（768 行） | `IS`, `1/16`, `1/1` | `0x01` | 38 |
| 3 | `L3_maxpool2x2_7x7x16` | `SRAM+0x0000` → `SRAM+0x1880` | `1 / 0 / 0`（VCE） | `VCE`, `0/0`, `1/1` | `0x00` | 25 |
| 4 | `L4_fc_784to64` | `SRAM+0x1880` → `SRAM+0x0000` | `1 / 1 / 6`（768 行） | `WS`, `1/4`, `1/1` | `0x01` | 27 |
| 5 | `L5_fc_64to10` | `SRAM+0x0000` → `SRAM+0x1880` | `1 / 1 / 6`（768 行） | `WS`, `1/1`, `1/1` | `0x01` | 27 |
| 6 | `L6_softmax_10` | `SRAM+0x1880` → `GRAPH_OUT` | `1 / 0 / 0`（VCE） | `VCE`, `0/0`, `1/1` | `0x00` | 7 |

在全部 20 条 `NpuCmdReloc` 记录中：第 0 层贡献 2 条 `kRelocGraphIn`（分别修补 `NPU_REG_LHS_BASE` 与 `NPU_REG_CONV_INPUT_BASE`）和 4 条 `kRelocWeightsBlob`（权重、偏置、乘数、移位）；第 2、4、5 层各贡献 4 条 `kRelocWeightsBlob`（共 12 条）；第 6 层贡献 1 条 `kRelocWeightsBlob`（Softmax 查找表）与 1 条 `kRelocGraphOut`（`NPU_REG_DST_BASE`），总计 $2 + 4 + 12 + 1 + 1 = 20$ 条。第 1、3 层为片上特征图之间的最大池化操作，不涉及任何片外基址，故产生 0 条重定位记录。

#### 步骤四：片上加载与推理执行

在 RV32IM 端调用 `interpreter.AllocateTensors()` 时，`PrepareV2()` 将 1512 B 命令流复制到 Tensor Arena 持久区，一次性完成 17 条 `kRelocWeightsBlob` 的原位地址修补，并将 2 条 `kRelocGraphIn` 与 1 条 `kRelocGraphOut` 登记至 `in_patches[]` 和 `out_patches[]`。随后 `TryInitFastInvoke()` 完成首次输入输出地址预热修补。进入推理循环后，每次调用 `FastInvoke()` 均命中地址缓存，处理器仅通过一次 MMIO 写操作启动 `npu_cmd_fetcher`，硬件自主完成全部 7 层算子的连续突发执行与片上乒乓流转。

---

## 第二部分 硬件算子参数计算与数值语义

### 2.1 GEMM 与卷积几何分块参数计算

本硬件脉动阵列的基本计算瓦片尺寸固定为 $\text{TILE\_SIZE} = 16$。在驱动与寄存器接口（`drivers/dsa_conv_impl.h` 与 `scripts/models/npuc_compiler.py`）中，二维矩阵乘法 $\mathbf{Y}_{[\text{rows}, \text{cols}]} = \mathbf{A}_{[\text{rows}, \text{depth}]} \times \mathbf{B}_{[\text{cols}, \text{depth}]}^T$ 的三个公开维度分别映射至：`NPU_REG_K = rows`（输出行数，卷积中为 $H_{\text{out}} \times W_{\text{out}}$）、`NPU_REG_N = depth`（规约深度，卷积中为 $K_h \times K_w \times C_g$）、`NPU_REG_M = cols`（输出列数，即输出通道数 $C_{\text{out}}$）。

![GEMM 分块几何规划与硬件 im2col（C=1 / C=3）kx 打包映射](figures/sw_gemm_tiling_im2col_pack.png)

#### WS 与 IS 数据流维度映射及 `gempact_plan_tiling`

如图 2 左侧所示，`drivers/gempact_tiling.h` 中的 `gempact_plan_tiling()` 函数同时服务于权重驻留（WS，`is_mode = 0`）与输入激活驻留（IS，`is_mode = 1`）两种数据流。在 IS 模式下，脉动阵列在物理上交换了流式操作数与驻留操作数，因此规划器先将流维度 $sr$ 与驻留维度 $sc$ 互换：

$$(sr, sc) = \begin{cases} (\text{rows}, \text{cols}), & \text{is\_mode} = 0\text{ (WS)} \\ (\text{cols}, \text{rows}), & \text{is\_mode} = 1\text{ (IS)} \end{cases}$$

随后按 $\text{size} = 16$ 计算流方向瓦片数 $tr = \lceil sr / 16 \rceil$ 与驻留方向瓦片数 $tc = \lceil sc / 16 \rceil$。硬件解码器仅支持 2 的整数次幂与特例因子 `25` 作为合法复用因子集合 $\mathcal{U} = \{2^0, 2^1, \dots, 2^{15}\} \cup \{25\}$（其中 `25` 专为 $28 \times 28$ 或 $20 \times 20$ 等典型小图单组覆盖而设）。`gempact_floor_supported(x)` 向下取整至不超过 $x$ 的最大合法复用因子：

- 流方向复用上界 $rc = \text{floor\_supported}(\max(1, \lfloor \text{cache} / 2 \rfloor))$，其中 `cache` 为输入激活缓冲槽位总数，除以 2 预留双缓冲乒乓空间。
- 驻留方向复用上界 $wc = \text{floor\_supported}(\min(tc, \text{ps}))$，其中 `ps` 为硬件部分和帧槽位上限（`PS_FRAME_COUNT = 16`）。
- 结合调用方请求值 `req_r`、`req_w` 裁剪得到最终复用因子 $R$（`ia_reuse`）与 $W$（`w_reuse`）。当处于 `is_mode = 1` 且 `per_channel = 1` 时，由于 IS 逐通道参数表按 2 的幂掩码寻址，若 $R = 25$ 则强制回退至 $R = 16$。

确定 $(R, W)$ 后，二维分组数量与尾组有效瓦片数按下式计算并写入寄存器：

$$G_r = \left\lceil \frac{tr}{R} \right\rceil, \quad \text{row\_tail\_tiles} = \begin{cases} tr \bmod R, & tr \bmod R \neq 0 \\ R, & tr \bmod R = 0 \end{cases}$$

$$G_c = \left\lceil \frac{tc}{W} \right\rceil, \quad \text{col\_tail\_tiles} = \begin{cases} tc \bmod W, & tc \bmod W \neq 0 \\ W, & tc \bmod W = 0 \end{cases}$$

#### 部分和容量上界与 `gempact_plan_capacity` 求解

当规约深度 $\text{depth} > 16$（即规约瓦片数 $K_t = \lceil \text{depth} / 16 \rceil > 1$）时，部分和缓冲区必须在一个分组内完整保留全部活跃行与 $W$ 个列瓦片的 32 位整型累加值。由于每行包含 16 个 `INT32` 通道（占 $16 \times 4 = 64\text{ B}$），`gempact_task_payload_bound()` 定义的精确未压缩（RAW）部分和字节容量上界为：

$$B_{\text{payload}}(R, W) = \min(sr, R \cdot 16) \times W \times 16 \times 4 \;\;(\text{字节})$$

`gempact_plan_capacity()` 首先检查 `gempact_plan_tiling()` 给出的最大合法对 $(R_{\max}, W_{\max})$ 是否满足 $B_{\text{payload}} \le \text{pool\_bytes}$；若超出容量池限制，则在 $17 \times 17$ 个候选对 $(R, W) \in \mathcal{U}^2$（$R \le R_{\max}, W \le W_{\max}$）中穷举满足 $B_{\text{payload}}(R, W) \le \text{pool\_bytes}$ 的可行解，并按以下字典序选取最优分块：

1. 最小化读写带宽近似代价函数：$\text{cost}(R, W) = sr \cdot \lceil tc / W \rceil + sc \cdot \lceil tr / R \rceil$；
2. 代价相同时，最大化单组复用面积 $\text{area} = R \cdot W$；
3. 面积仍相同时，最小化部分和字节上界 $B_{\text{payload}}(R, W)$。

在离线编译器 `solve_gemm_tiling()` 中，除上述 `pool_bytes` 检查外，还进一步校验部分和目录行数 $\min(sr, R \cdot 16) \times W \le \text{PS\_DIR\_ROWS} = 1024$。若在给定 `ps_banks` 下非切片 RAW 模式（`ps_control = 0x01`）无法容纳，则回退至 16 行切片模式（`SLICE_16`，`ps_control = 0x07`），以 $\min(\text{rows\_grp}, 16) \times W \times 64 \le \text{ps\_bytes}$ 作为兜底可行性条件。

#### 几何分块算例：MNIST 第 0 层卷积与第 4 层全连接

- **算例 A（MNIST `L0_conv3x3_1to8`，IS 模式）**：输出像素 $\text{rows} = 28 \times 28 = 784$，规约深度 $\text{depth} = 3 \times 3 \times 1 = 9$，输出通道 $\text{cols} = 8$。在 IS 模式下交换维度得 $sr = 8, sc = 784$，对应瓦片数 $tr = \lceil 8/16 \rceil = 1$，$tc = \lceil 784/16 \rceil = 49$。片上分配 `scratch_banks = 1`、`ia_banks = 1`、`ps_banks = 6`（`ps_bytes = 49152 B`）。求解器选中 $R = 1, W = 16$，则 $G_r = \lceil 1/1 \rceil = 1$（`row_tail_tiles = 1`），$G_c = \lceil 49/16 \rceil = 4$（`col_tail_tiles = 49 \bmod 16 = 1`）。因 $K_t = \lceil 9/16 \rceil = 1$，单轮规约即完成写回，无跨轮部分和驻留压力，`ps_control = 0x01`。
- **算例 B（MNIST `L4_fc_784to64`，WS 模式）**：$\text{rows} = 1, \text{depth} = 784, \text{cols} = 64$。在 WS 模式下 $sr = 1, sc = 64$，瓦片数 $tr = 1, tc = 4, K_t = \lceil 784/16 \rceil = 49 > 1$。求解器选中 $R = 1, W = 4$，分组数为 $G_r = 1, G_c = 1$（尾瓦片数分别为 $1$ 和 $4$）。代入容量上界公式：
  $$B_{\text{payload}}(1, 4) = \min(1, 16) \times 4 \times 16 \times 4 = 256\text{ B} \ll 49152\text{ B}$$
  目录行数 $1 \times 4 = 4 \le 1024$，完全满足非切片 RAW 驻留条件（`ps_control = 0x01`）。

---

### 2.2 硬件图像转列（im2col）几何参数与 C=1/3 通道 `kx` 打包编码

对于非逐点卷积（或带步幅、填充、空洞的卷积），NPU 硬件前端 `conv_im2col_frontend.sv` 在线将 NHWC 布局的 8 位输入特征图按需展开为二维逻辑矩阵，避免在内存中物化膨胀后的 `im2col` 矩阵。

#### 硬件 im2col 几何参数与寄存器对齐规则

如图 2 右侧上方所示，对于输出像素坐标 $(o_y, o_x)$ 与卷积核内位置 $(k_y, k_x, c_g)$，对应的输入特征图坐标按下式计算：

$$\text{in\_y} = o_y \cdot \text{stride\_h} + k_y \cdot \text{dilation\_h} - \text{pad\_top}, \quad \text{in\_x} = o_x \cdot \text{stride\_w} + k_x \cdot \text{dilation\_w} - \text{pad\_left}$$

若 $\text{in\_y} \notin [0, H_{\text{in}})$ 或 $\text{in\_x} \notin [0, W_{\text{in}})$，硬件前端直接输出零值；有效像素则在读取后加上有符号输入偏移量 `input_offset`（即 $-Z_{\text{in}} \in [-127, 128]$）并符号扩展为 16 位整型（`INT16`），送入阵列加载器。因此，`drivers/dsa_conv_impl.h` 在配置硬件卷积寄存器时遵循三项严格约定：

1. **左操作数行步幅对齐**：由于前端输出为 16 位对齐瓦片流，逻辑行字节步幅按 16 元素向上取整并乘以 2 字节：
   $$\text{NPU\_REG\_LHS\_STRIDE\_B} = \left\lceil \frac{K_h \cdot K_w \cdot C_g}{16} \right\rceil \times 16 \times 2$$
2. **零点寄存器归零**：由于 `input_offset` 已由 `NPU_REG_CONV_INPUT_OFFSET` 在前端完成加法补偿，因此 `NPU_REG_LHS_ZP` 与 `NPU_REG_RHS_ZP` 必须清零，并置位 `NPU_CTRL_CFG_16BITS_IA | NPU_CTRL_HW_CONV`。
3. **成对 16 位维度打包**：`dsa_conv_pair(first, second) = (first & 0xFFFF) | ((second & 0xFFFF) << 16)` 将高宽、通道、步幅、空洞与填充成对压入单个 32 位寄存器（`0x078`–`0x094`）。

此外，为了防止大空间窗口冲刷 4 KiB 片上 `im2col` 行缓存，`gempact_set_im2col_geometry()` 与 `npuc_compiler.py` 建立了缓存工作集模型：给定单组同时覆盖的输出像素数 $\text{positions} = \min(\text{rows}, (W \text{ if IS else } R) \times 16)$，活跃输入行数跨度为 $\text{in\_rows\_span} = \min(H_{\text{in}}, \lceil \text{positions} / W_{\text{out}} \rceil \cdot \text{stride\_h})$，其缓存占用 $\text{footprint} = \text{in\_rows\_span} \cdot W_{\text{in}} \cdot C_{\text{in}}$。当 $\text{footprint} > 4096\text{ B}$ 且 $K_t > 1$ 时，代价模型按溢出比例施加缓存未命中周期惩罚。

#### C=1 与 C=3 通道下的 `kx` 跨像素打包参数编码

在首层卷积（典型输入为单通道灰度图 $C=1$ 或三通道 RGB 图像 $C=3$）中，单像素通道数远小于 64 位 AXI 总线单拍 8 字节（`LANES = 8`）的吞吐宽度。若每拍仅处理单个 $(k_y, k_x)$ 像素，总线利用率将跌至 $1/8$ 或 $3/8$。为此，`rtl/npu/conv/im2col/conv_im2col_frontend.sv` 在配置状态 `ST_CFG4` 中硬件自动检测并激活跨 `kx` 打包使能标志：

$$\text{pack\_c1\_en\_q} = (\neg \text{input\_s16}) \land (\text{dilation\_w} = 1) \land (1 < K_w \le 16) \land (C_g = C_{\text{in}} = 1)$$

$$\text{pack\_c3\_en\_q} = (\neg \text{input\_s16}) \land (\text{dilation\_w} = 1) \land (1 < K_w \le 16) \land (C_g = C_{\text{in}} = 3)$$

激活后，前端在单拍内通过显式 6 输入查找表（LUT6）组合逻辑并行生成 8 路字节有效掩码 `mask_val_k[7:0]`，其由当前瓦片剩余列数掩码 `m_act_max_k`、64 位字内字节偏移容量掩码 `m_cap_k`（满足 $l < 8 - \text{s0\_byte\_off}$）以及通道打包掩码 `m_pack_k` 逐位与运算得到：

1. **$C = 1$ 打包掩码与步进编码**：对于通道索引 $l \in \{1, \dots, 7\}$（$l = 0$ 恒有效），核宽剩余约束与图像右边界约束分别为：
   $$\text{m\_c1\_kx\_k}[l] = \text{cur\_kx\_rem\_m1}[3] \lor (l \le \text{cur\_kx\_rem\_m1}[2:0])$$
   $$\text{m\_c1\_x\_k}[l] = \text{cur\_x\_rem\_hi\_nz} \lor (l \le \text{cur\_x\_rem\_m1}[2:0])$$
   单拍有效字节数 `step_val_k` 由 8 位温度计码 `m8_v_w = mask_val_k` 直接编码为 4 位二进制数，且像素横坐标增量 `pack_dkx_k` 直接等于 `step_val_k`。以 MNIST 第 0 层（$C=1, K_w=3$）为例，当 `cur_kx_rem_m1 = 2` 且未触及图像右边界与字边界时，`mask_val_k = 8'b0000_0111`，单拍打包 $k_x \in \{0, 1, 2\}$ 共 3 个连续像素，`pack_dkx_k = 3`，将地址生成迭代次数直接缩减为原来的 $1/3$。

2. **$C = 3$ 打包掩码与跨像素增量编码**：由于每像素占 3 字节（R、G、B），8 字节单拍最多跨越 2 至 3 个相邻 $k_x$ 像素，具体跨度取决于当前像素剩余未读通道数 $\text{cur\_ch\_rem} \in \{3, 2, 1\}$。前端针对每个字节槽 $l \in \{1, \dots, 7\}$ 分别展开 `m_c3_kx_k[l]` 与 `m_c3_x_k[l]`（例如 $l=1$ 要求 $\text{ch\_rem} \ge 2 \lor \neg \text{kx\_last}$；$l=3$ 要求 $\neg \text{kx\_last}$；$l=6$ 要求剩余核宽至少 2 像素），随后用 3 路温度计比较信号提取跨越的完整像素数：
   - $\text{dkx\_ge1\_k}$：$\text{ch\_rem}=3$ 时取 `m8_v_w[2]`；$\text{ch\_rem}=2$ 时取 `m8_v_w[1]`；$\text{ch\_rem}=1$ 时恒为 `1`。
   - $\text{dkx\_ge2\_k}$：$\text{ch\_rem}=3$ 时取 `m8_v_w[5]`；$\text{ch\_rem}=2$ 时取 `m8_v_w[4]`；$\text{ch\_rem}=1$ 时取 `m8_v_w[3]`。
   - $\text{dkx\_ge3\_k}$：$\text{ch\_rem}=3$ 时恒为 `0`；$\text{ch\_rem}=2$ 时取 `m8_v_w[7]`；$\text{ch\_rem}=1$ 时取 `m8_v_w[6]`。

   最终像素步进编码为 $\text{pack\_c3\_dkx\_pre} = \{\text{dkx\_ge2\_k},\; \text{dkx\_ge3\_k} \lor (\text{dkx\_ge1\_k} \land \neg \text{dkx\_ge2\_k})\} \in \{0, 1, 2, 3\}$。例如在 RGB $3 \times 3$ 卷积中，若当前 $\text{cur\_ch\_rem} = 3$、$k_x = 0$ 且 8 字节总线全部有效（`m8_v_w = 8'hFF`），则 Lane 0–2 装载 $(k_x, \text{RGB})$，Lane 3–5 装载 $(k_x+1, \text{RGB})$，Lane 6–7 装载 $(k_x+2, \text{RG})$；此时 `dkx_ge1_k = 1`、`dkx_ge2_k = 1`、`dkx_ge3_k = 0`，输出 `pack_dkx_k = 2`，下一拍自动推进至 $k_x+2$ 且将 $\text{cur\_ch\_rem}$ 更新为 `1` 以续取该像素的 B 通道，整个 9 字节行核仅需 2 拍即可完成装载。

---

### 2.3 定点重量化参数计算与硬件向最近偶数舍入数值语义

卷积与全连接层在脉动阵列内以 32 位有符号整数完成乘累加并加上 32 位偏置，得到累加值 $\text{acc} \in [-2^{31}, 2^{31}-1]$。为将其映射回目标输出量化空间，需要乘以实数有效缩放因子：

$$M_{\text{eff}} = \frac{S_{\text{in}} \cdot S_w}{S_{\text{out}}}$$

为避免片上浮点运算，软件栈通过 `QuantizeMultiplier()` 将 $M_{\text{eff}}$ 转换为定点乘数与右移位数对 $(\text{multiplier}, \text{shift})$，并由硬件重量化引擎 `vec_requant.sv` 以无偏的向最近偶数舍入（Round-to-Nearest-Even, RNE）语义精确执行。

![定点重量化参数计算与硬件向最近偶数舍入流水线](figures/sw_requant_pipeline_rne.png)

#### `QuantizeMultiplier` 求解与硬件参数预处理

对照 `scripts/models/npuc_compiler.py` 中的 `quantize_multiplier()`（与 TFLM `tflite::QuantizeMultiplier` 逐比特一致），给定双精度实数 $M_{\text{eff}} > 0$，求解步骤如下：

1. **标准二进制尾数-指数分解**：调用 `math.frexp(M_eff)` 得到 $(q, s)$，满足 $M_{\text{eff}} = q \cdot 2^s$ 且 $q \in [0.5, 1.0)$。
2. **Q31 定点量化与上界归一化**：计算 $q_{\text{fixed}} = \lfloor q \cdot 2^{31} + 0.5 \rfloor$。若因向最近偶数舍入进位导致 $q_{\text{fixed}} = 2^{31}$，则令 $q_{\text{fixed}} \leftarrow 2^{30}$ 且 $s \leftarrow s + 1$，确保 $\text{multiplier} = q_{\text{fixed}} \in [2^{30}, 2^{31} - 1]$ 严格为正 32 位有符号整数。
3. **移位范围限幅**：若 $s < -31$，置 $(\text{multiplier}, \text{shift}) = (0, 0)$；若 $s > 30$，饱和置 $(\text{multiplier}, \text{shift}) = (2^{31} - 1, 30)$。

由上述定义可得精确的定点缩放恒等式：

$$\text{acc} \cdot M_{\text{eff}} \approx \frac{\text{acc} \cdot \text{multiplier}}{2^{31 - \text{shift}}}$$

当逐通道参数通过 DMA 装载进 `vec_requant.sv` 时，`rtl/npu/writeback/requant/requant_pkg.sv` 中的 `requant_prepare_multiplier()` 与 `requant_prepare_amount()` 对其执行实时预处理：

- **INT8 输出模式（`use_s16 = 0`）**：乘数原样保留 32 位；总算术右移位数 $\text{amount}[6:0]$ 按 $\text{amount} = 31 - \text{shift}$ 计算。当 $\text{shift} \ge 31$ 时钳位为 `0`；当 $\text{shift} < -32$ 时置位清零标志 `amount[6] = 1`（对应 `amount = 64`），强制输出商为 `0`。
- **INT16 输出模式（`use_s16 = 1`）**：对 32 位乘数高 16 位执行向最近偶数舍入（正向饱和上限 `32767`），并将总右移位数调整为 $\text{amount} = 15 - \text{shift}$（下界 `0`，$\text{shift} < -48$ 时钳位至 `63`）。

#### 硬件两级算术右移与向最近偶数舍入流水线

如图 3 中部所示，`vec_requant.sv` 实例化 `p_compute_lanes = 8` 路并行 `requant_compute_lane`，每条通道具有 `REQUANT_LATENCY = 7` 拍固定流水延迟：

1. **有符号乘法（S0–S2）**：输入 32 位累加值 `acc` 与 32 位正乘数 `multiplier` 相乘，生成 64 位有符号乘积 $P[63:0] = \text{acc} \times \text{multiplier}$。
2. **第 1 级粗算术右移（S3，`requant_shift_pipeline.sv`）**：将 $P$ 低位拼接 2 比特零构成 66 位中间数 $\text{coarse\_s0} = \{P[63:0], 2\text{'b00}\}$（最低两位依次预留给保护位 $G$ 与粘滞位 $S$）。按 `amount[5:3]` 依次执行 32 位、16 位、8 位有符号算术右移，每一步都将所有移出比特按位或归约至最低位，确保不丢失任何非零余数信息；同时并行检查高位符号扩展一致性生成 `coarse_overflow_q`，寄存截取低 43 位 `coarse_q[42:0]`。
3. **第 2 级细算术右移与 RNE 进位判定（S4）**：按 `fine_amount_q[2:0]` 依次执行 4 位、2 位、1 位算术右移并持续维护粘滞位，得到 43 位结果 `fine_s3`。从中提取 34 位有符号商 $Q = \text{fine\_s3}[35:2]$、商最低位 $\text{LSB} = \text{fine\_s3}[2]$、保护位 $G = \text{fine\_s3}[1]$ 以及粘滞位 $S = \text{fine\_s3}[0]$。当未发生清零时，向最近偶数舍入进位标志为：
   $$\text{inc} = (\neg \text{zero\_q}) \land G \land (S \lor \text{LSB})$$
   该逻辑精确对应二补数算术右移（向负无穷取整）上的标准 RNE 规则：小数部分严格小于 $0.5$ 时 $G=0 \Rightarrow \text{inc}=0$；严格大于 $0.5$ 时 $G=1, S=1 \Rightarrow \text{inc}=1$；恰好等于 $0.5$ 时 $G=1, S=0$，仅当商为奇数（$\text{LSB}=1$）时加 1 进位至相邻偶数。
4. **溢出饱和、零点偏移与激活钳位（S5–S6）**：若 `coarse_overflow_q || fine_overflow_fast` 为真，将商饱和至 34 位有符号极值（$-2^{33}$ 或 $2^{33}-1$）；随后计算 $\text{shifted} = Q + \text{inc} + Z_{\text{out}}$（INT16 模式下 $Z_{\text{out}} = 0$），最终钳位至 $[\text{act\_min}, \text{act\_max}]$ 输出至下游打包器 `requant_to_oa_packer`。

#### 完整定点重量化手算算例

**算例 1（MNIST 第 0 层 `L0_conv3x3_1to8` 通道 0 实测参数）**：

- 已知缩放因子：$S_{\text{in}} = 0.003921568859$，$S_{w,0} = 0.003972533159$，$S_{\text{out}} = 0.008561507799$，输出零点 $Z_{\text{out}} = -128$，激活区间 $[-128, 127]$。
- 计算有效缩放因子：
  $$M_{\text{eff}} = \frac{0.003921568859 \times 0.003972533159}{0.008561507799} \approx 0.001819604992$$
- 尾数-指数分解：`math.frexp(0.001819604992)` 得 $q = 0.931637755866$，$\text{shift} = -9$。
- 定点乘数与右移位数：
  $$\text{multiplier} = \lfloor 0.931637755866 \times 2^{31} + 0.5 \rfloor = 2000676847\;(\text{0x773FE7EF})$$
  $$\text{amount} = 31 - (-9) = 40 = (5 \ll 3) + 0$$
- 设某输出像素累加值 $\text{acc} = 10000$（实数参考值 $10000 \times M_{\text{eff}} = 18.19605$）：
  1. 64 位乘积：$P = 10000 \times 2000676847 = 20{,}006{,}768{,}470{,}000$。
  2. 右移 $40$ 位（$2^{40} = 1{,}099{,}511{,}627{,}776$）：商 $Q = \lfloor P / 2^{40} \rfloor = 18$（$\text{LSB} = 0$），余数 $r = 215{,}559{,}169{,}888 < 2^{39}$，故保护位 $G = 0$，粘滞位 $S = 1$。
  3. 舍入与零点偏移：$\text{inc} = 0 \land (1 \lor 0) = 0$，$\text{rounded} = 18$，加 $Z_{\text{out}} = -128$ 得 $-110$，钳位后输出 `INT8` 值 `-110`。
- 设另一累加值 $\text{acc} = -10000$（实数参考值 $-18.19605$）：
  1. 64 位乘积：$P = -20{,}006{,}768{,}470{,}000$。
  2. 二补数算术右移 $40$ 位：商 $Q = \lfloor P / 2^{40} \rfloor = -19$（$\text{LSB} = 1$），非负余数 $r = P - (-19) \cdot 2^{40} = 883{,}952{,}457{,}888 > 2^{39}$，故 $G = 1, S = 1$。
  3. 舍入与钳位：$\text{inc} = 1 \land (1 \lor 1) = 1$，$\text{rounded} = -19 + 1 = -18$，加 $Z_{\text{out}} = -128$ 得 $-146$，经下界钳位后输出 `-128`。

**算例 2（精确中点 Ties-to-Even 奇偶对照）**：

设 $M_{\text{eff}} = 0.5$，则 `frexp(0.5)` 得 $q = 0.5, \text{shift} = 0$，对应 $\text{multiplier} = 2^{30} = 1073741824$，$\text{amount} = 31$。
- 当 $\text{acc} = 5$（精确值 $2.5$）：$P = 5 \cdot 2^{30}$，右移 31 位得商 $Q = 2$（偶数，$\text{LSB} = 0$），余数恰好为 $2^{30}$ 故 $G = 1, S = 0$。硬件计算 $\text{inc} = 1 \land (0 \lor 0) = 0$，结果为偶数 $2$。
- 当 $\text{acc} = 7$（精确值 $3.5$）：$P = 7 \cdot 2^{30}$，右移 31 位得商 $Q = 3$（奇数，$\text{LSB} = 1$），余数仍为 $2^{30}$ 故 $G = 1, S = 0$。硬件计算 $\text{inc} = 1 \land (0 \lor 1) = 1$，结果为偶数 $4$。

---

### 2.4 VCE 算子与 Softmax 参数计算及寄存器位域编码

向量计算引擎（VCE）通过 `NPU_CTRL_VECTOR_ENGINE`（`bit 8`）与 `NPU_REG_VECTOR_OP`（`0x0B0`）选择子算子，共享 `vec_requant.sv` 的定点重量化通道及片上缓存。

#### 深度可分离卷积、平均池化与逐元素加法参数规则

对照 `drivers/dsa_vector.h`、`drivers/dsa_vector_impl.h` 与 `scripts/models/npuc_compiler.py`，三类典型 VCE 算子的参数约束与计算如下：

1. **深度可分离卷积（`DSA_VECTOR_OP_DW_S8 = 0`）**：
   - 滤波器采用 `[K_h, K_w, C]` 布局（通道乘数为 1），最大核抽头数限制为 $K_h \cdot K_w \le \text{DSA\_DW\_MAX\_TAPS} = 49$（支持至 $7 \times 7$）。
   - INT8 模式下启用 `NPU_CTRL_PER_CHANNEL`（`bit 2`），逐通道有效缩放因子 $M_{\text{eff}, c} = S_{\text{in}} \cdot S_{w,c} / S_{\text{out}}$ 通过 `QuantizeMultiplier` 求解并写入 `NPU_REG_Q_MULT` 与 `NPU_REG_Q_SHIFT`；输入零点补偿 $-Z_{\text{in}} \in [-127, 128]$ 写入 `NPU_REG_CONV_INPUT_OFFSET`。
   - INT16 宽模式（`vector_s16 = 1`，`dsa_vector_s16_try()`）要求 `input_offset = output_offset = 0`、偏置 8 字节对齐（`int64_t`），且校验累加界 $\text{bound} = K_h K_w \times 32768 \times 128 \le 2^{47} - 1$，同时每个通道偏置满足 $b_c \in [-2^{47} + \text{bound},\; 2^{47} - 1 - \text{bound}]$ 且 $\text{shift}_c \in [-31, 7]$，以防止 48 位内部累加器溢出。

2. **平均池化与最大池化（`DSA_VECTOR_OP_AVGPOOL_S8 = 1` / `MAXPOOL_S8 = 2`）**：
   - INT8 模式最大抽头数支持至 `DSA_POOL_MAX_TAPS = 256`（即 $16 \times 16$ 窗口），要求单位空洞（`dilation_h = dilation_w = 1`）、`input_offset = output_offset = 0`，且首尾输出窗口均须落入输入特征图有效范围内：$\text{pad\_top} < K_h$、$\text{pad\_left} < K_w$、$(H_{\text{out}} - 1) \cdot \text{stride\_h} - \text{pad\_top} < H_{\text{in}}$ 与 $(W_{\text{out}} - 1) \cdot \text{stride\_w} - \text{pad\_left} < W_{\text{in}}$。
   - 平均池化在硬件内按窗口内实际有效（非填充）像素数执行除法并向最近偶数舍入，最终钳位至 `[act_min, act_max]`。

3. **逐元素加法（`DSA_VECTOR_OP_ADD_S8 = 9`）与融合卷积加法（`LAYER_CONV_ADD_FUSED`）**：
   - 两个 8 位输入张量各自经历零点补偿、左移 $2^{\text{left\_shift}}$（$\text{left\_shift} \in [0, 22]$）以及独立 Q31 定点缩放（$\text{shift}_{1,2} \in [-31, 0]$），求和后再执行一次输出 Q31 缩放（$\text{output\_shift} \in [-31, 30]$）、加输出零点并钳位：
     $$y_i = \text{clamp}\!\Bigl(\text{rne\_scale}\bigl(\text{rne\_scale}((x_{1,i} + \text{off}_1) \cdot 2^{L},\, m_1, s_1) + \text{rne\_scale}((x_{2,i} + \text{off}_2) \cdot 2^{L},\, m_2, s_2),\, m_{\text{out}}, s_{\text{out}}\bigr) + Z_{\text{out}},\; a_{\min},\, a_{\max}\Bigr)$$
   - 在融合卷积加法模式（`npuc_compiler.py` 第 1072–1089 行）下，上述参数被紧凑打包至 3 个专用融合控制寄存器的位域中：

| 寄存器名与偏移 | 位域划分 | 编码表达式 | 具体数值编码示例 |
| :--- | :--- | :--- | :--- |
| `NPU_REG_FUSE_CTRL` (`0x15C`) | `[0]` 使能，`[15:8]` $Z_{\text{out}}$，`[23:16]` $a_{\min}$，`[31:24]` $a_{\max}$ | `1 \| ((Z_out & 0xFF) << 8) \| ((a_min & 0xFF) << 16) \| ((a_max & 0xFF) << 24)` | 设 $Z_{\text{out}}=-128$ (`0x80`), $a_{\min}=-128$ (`0x80`), $a_{\max}=127$ (`0x7F`)，则编码为 `0x7F808001` |
| `NPU_REG_FUSE_ZP` (`0x164`) | `[8:0]` $\text{off}_1$（9 位有符号），`[24:16]` $\text{off}_2$（9 位有符号） | `(off1 & 0x1FF) \| ((off2 & 0x1FF) << 16)` | 设 $\text{off}_1 = 128$ (`0x080`), $\text{off}_2 = 128$ (`0x080`)，则编码为 `0x00800080` |
| `NPU_REG_FUSE_OUT_SHIFT` (`0x16C`) | `[5:0]` $s_0$，`[13:8]` $s_1$，`[21:16]` $s_2$（均为 6 位右移量） | $s_0 = 31 - s_1^{\text{in}} - L$，$s_1 = 31 - s_2^{\text{in}} - L$，$s_2 = 31 - s_{\text{out}}$ | 设 $L=20$, $s_1^{\text{in}}=-1$, $s_2^{\text{in}}=-2$, $s_{\text{out}}=-19$，得 $s_0=12$ (`0x0C`), $s_1=13$ (`0x0D`), $s_2=50$ (`0x32`)，编码为 `0x00320D0C` |

#### Softmax 查找表与硬件牛顿迭代倒数参数计算

Softmax 算子（`DSA_VECTOR_OP_SOFTMAX_S8 = 10`）将指数近似与归一化拆分为“离线 256 项定点查找表”与“片上牛顿迭代倒数”两阶段协作，输出固定对应量化参数 $S_{\text{out}} = 1/256$、$Z_{\text{out}} = -128$。

1. **批大小与深度寄存器位域编码（`NPU_REG_VECTOR_LENGTH`, `0x0B4`）**：
   `drivers/dsa_softmax.h` 与 `npuc_compiler.py` 将行数 `num_rows`（高 16 位，单行时写 0 兼容旧协议）与类别深度 `depth`（低 16 位）合并编码为：
   $$\text{encoded\_len} = \bigl((\text{num\_rows} > 1 \;?\; \text{num\_rows} : 0) \ll 16\bigr) \;\big|\; (\text{depth} \ \& \ \text{0xFFFF})$$
   例如对 MNIST 第 6 层（`num_rows = 1`, `depth = 10`），`encoded_len = 0x0000000A`；若批处理 16 行、深度 10，则 `encoded_len = 0x0010000A`。

2. **离线 256 项 Q0.31 指数查找表计算（`populate_softmax_vce_table`）**：
   由于输入为 8 位有符号整数，任意元素与行最大值的非正差值 $d = x_i - x_{\max} \in [-255, 0]$ 仅有 256 种离散取值（索引 `distance = -d ∈ [0, 255]`）。离线编译器采用与 `gemmlowp` 逐比特一致的 `Q5.26` 定点指数算法预计算 256 项 `Q0.31` 表格（共 1024 B）：
   - 设整数位宽 $I = 5$，计算实数缩放系数 $\alpha = \min(\beta \cdot S_{\text{in}} \cdot 2^{26},\; 2^{31} - 1)$，通过 `QuantizeMultiplier(alpha)` 求得 $(m_{\text{in}}, l_{\text{in}})$。
   - 计算有效输入截断半径 $\text{diff\_min} = -\lfloor (2^5 - 1) \cdot 2^{26} / 2^{l_{\text{in}}} \rfloor$。凡满足 $d < \text{diff\_min}$ 的项直接置 `0`。
   - 其余项先将 $d$ 缩放至 `Q5.26` 负数 $a$，将其拆分为区段余数 $a_{\text{mod}} \in [-1/4, 0)$ 与 $1/4$ 整数倍商值；前者在 $[-1/8, 1/8)$ 上用 4 阶泰勒多项式（常数项 $\text{round}(e^{-1/8} \cdot 2^{31}) = 1895147668$，三阶系数 $\text{round}(\frac{1}{3} \cdot 2^{31}) = 715827883$）求值，后者按 7 级桶形乘子（依次对应 $e^{-2^{-2}}, e^{-2^{-1}}, e^{-1}, e^{-2}, e^{-4}, e^{-8}, e^{-16}$ 的 Q0.31 定点值）累乘；当 $a = 0$ 时直接返回 `0x7FFFFFFF`（即 $1 - 2^{-31}$）。

3. **硬件归一化与 3 轮牛顿-拉夫逊（Newton-Raphson）迭代倒数（`rtl/npu/vector/vector_datapath.sv`）**：
   `vector_softmax` 状态机对每一行数据依次执行四个阶段：
   - **最大值扫描与查表累加（`FIND_MAX` → `LUT_REQUEST/WAIT`）**：扫描找出行最大值 $x_{\max}$，以 `lut_index = maximum - input_data` 从 1024 B 查找表读取 `Q0.31` 指数值 `exp_i` 存入片上缓存；同时将其 RNE 右移 12 位转为 `Q12.19`（`sum_i_value = lut_rsp_data[31:12]`）送入累加器 `u_sum` 求得总和 $\Sigma \in [2^{19}, 2^{31})$。
   - **前导零归一化（`NORMALIZE` → `NORMALIZE_COMMIT`）**：利用 8/4/2/1 级桶形移位器计算 $\Sigma$ 的前导零数 `leading_zeros` $\in [1, 12]$，将 $\Sigma$ 左移归一化为 $[1, 2)$ 区间并右移 1 位构造 `Q0.31` 归一化分母 $d = \text{half\_denominator} \in [0.5, 1.0)$；同时计算最终输出右移位数：
     $$\text{result\_shift} = 66 - \text{leading\_zeros}$$
   - **线性初值与 3 轮牛顿迭代（`RECIP_INIT` → `RECIP_ERROR/UPDATE` × 3 → `RECIP_SCALE`）**：在 $d \in [0.5, 1.0)$ 区间内，硬件使用标准一次逼近公式 $x_0 = \frac{48}{17} - \frac{32}{17} d$ 计算倒数初值（以 `Q2.29` 定点表示，等价于 `Q0.31` 下 $\frac{1}{2} x_0 = \frac{24}{17} - \frac{16}{17} d$，对应代码中的精确常数字面量 `32'd1515870810` $\approx \frac{12}{17} \cdot 2^{31}$ 与 `-32'sd1010580540` $\approx -\frac{8}{17} \cdot 2^{31}$）。随后执行 `iteration = 0, 1, 2` 共 3 轮迭代：
     $$r_k = 0.5 - d \cdot x_k \quad (\text{定点实现：}\text{residual} = \text{0x2000\_0000} - \text{rne\_q31}(d \cdot x_k))$$
     $$x_{k+1} = x_k + 4 \cdot x_k \cdot r_k \quad (\text{定点实现：}\text{update\_scaled} = \text{rne\_q31}(x_k \cdot r_k) \ll 2)$$
     3 轮二次收敛迭代结束后，精度超过 30 位有效比特；进入 `RECIP_SCALE` 将 `estimate` 左移 1 位并饱和，得到最终 `Q0.31` 倒数 `reciprocal` $\approx 1 / (2d)$。
   - **输出缩放与零点映射（`OUTPUT_MULT` → `OUTPUT_STORE`）**：逐元素计算 64 位乘积 $\text{exp}_i \times \text{reciprocal}$，按 `result_shift`（深度 $\le 256$ 时恒在 $[54, 62]$，硬件先固定移出 48 位再细移 `result_shift - 48` 位）执行 RNE 舍入得到无符号 8 位概率字节 $p_i \in [0, 255]$，最后通过翻转最高位 `{ ~p_i[7], p_i[6:0] }` 等价完成减 128 零点偏移，输出有符号 `INT8` 结果 $[-128, 127]$。

#### Softmax 数值算例：MNIST 第 6 层（`L6_softmax_10`）

MNIST 第 6 层输入深度 `depth = 10`，$\beta = 1.0$，$S_{\text{in}} = 0.1589671373$。
- **离线查找表求解**：$\alpha = 1.0 \times 0.1589671373 \times 2^{26} \approx 10{,}668{,}103.57$，经 `QuantizeMultiplier` 求解后计算全部 256 项 `Q0.31` 指数表，前 4 项及截断项精确值为：`LUT[0] = 2147483647`（$1.0$）、`LUT[1] = 1831855933`（$e^{-0.15897} \approx 0.85302$）、`LUT[2] = 1562617784`（$0.72765$）、`LUT[3] = 1332951223`（$0.62070$）、`LUT[31] = 15550158`（$0.00724$）、`LUT[255] = 0`。
- **硬件归一化与倒数示例**：假设某次推理中 10 个类别中 1 个主类别取最大值（`distance = 0`，`LUT[0] >> 12 = 524288`），其余 9 个类别差值均为 31（`LUT[31] >> 12 = 3796`），则累加器总和 $\Sigma = 524288 + 9 \times 3796 = 558452$（二进制 20 位有效，前导零数 `leading_zeros = 12`）。归一化后 `half_denominator` 对应实数 $d = 558452 / 2^{20} \approx 0.532581$，输出右移量 $\text{result\_shift} = 66 - 12 = 54$。经 3 轮牛顿迭代求得 $1/d \approx 1.877647$，最终主类别输出概率 $524288 / 558452 \approx 0.93882$，映射为无符号字节 $\text{round}(0.93882 \times 256) = 240$（`0xF0`），翻转最高位后输出 `INT8` 值为 `112`（即 $240 - 128$）。
