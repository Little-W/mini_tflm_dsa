# NPUC v2 离线编译器软件设计与实现说明

本文针对异构片上系统（RV32IM 主控处理器与脉动阵列/向量计算引擎 NPU）的软件工具链，系统阐述 NPUC v2 离线编译器（`scripts/models/npuc_compiler.py`）、前端模型打包工具（`scripts/models/pack_mnist_cnn_cmd_stream.py` 与 `scripts/models/pack_resnet8_mobilenet_v2.py`）以及配套命令流构建接口（`drivers/dsa_cmd_stream.h`）的内部数据结构、数学模型、存储规划算法与二进制封装格式。硬件命令流提取器与端到端反压机制可对照查阅 [opt_cmd_stream_compiler.md](opt_cmd_stream_compiler.md)。

## 离线编译器整体定位与七阶段处理流水线

在无硬件浮点单元的 RV32IM 嵌入式处理器上，运行期逐层执行量化乘数计算、权重分块重排、片上分块搜索以及命令字组装会引入数百万至上千万个时钟周期的初始化延迟。NPUC v2 离线编译器将全部图级存储规划、延迟感知数据流决策、定点数值预计算与 64 位 Plan C 硬件命令流生成迁移至主机端一次性完成，使片上运行期简化为一次内存拷贝与单遍紧凑重定位表修补。

下图展示了编译器从前端计算图解析到单算子模型封装的七阶段内部处理流水线。

![NPUC v2 离线编译器七阶段内部处理流水线](figures/sw_compiler_seven_stage_pipeline.png)

七个编译阶段按严格的数据依赖顺序衔接：

1. **图解析与中间表示构建**：前端脚本通过 `parse_tflite_graph()` 解析 TFLite FlatBuffer 模型，或通过 `build_resnet8_layers()` 与 `build_mobilenetv1_layers()` 构建显式拓扑，跳过无计算语义的 `RESHAPE` 算子，生成规范化的 `LayerIR` 列表并绑定 `AddParams` 与 `CompilerConfig`。
2. **统一 64 KiB 片上 SRAM 生命周期规划**：`compile_graph_v2()` 依据图边尺寸与显式有向无环图（DAG）覆写信息，为每条层间特征图边分配片上共享暂存区（Scratchpad）槽位或片外 `ARENA` 槽位，并在满足 `48 KiB` 上限的前提下求解各层所需的 `layer_scratch_banks[i]`。
3. **常量权重打包与数值预计算**：编译器依次执行 16×16 权重分块重排（`pack_rhs_weights_s8()`）、逐通道 Q31 定点乘数与移位计算（`quantize_multiplier()`）以及 256 项 Softmax Q0.31 指数查找表生成（`populate_softmax_vce_table()`），按 16 字节或 4 字节对齐追加至常量块 `blob`。
4. **延迟感知 IS 与 WS 数据流分块求解**：对所有矩阵乘类算子，编译器识别可旁路硬件 im2col 的逐点卷积并降级为 `PW_GEMM`，随后调用 `solve_gemm_tiling()` 在给定 `scratch_banks` 与外部同步 RAM 8 周期读延迟下求得最优 `TilingPlan`。
5. **64 位命令流生成与前缀折入合并**：编译器将片上激活地址固化为 `0xF000_0000 + offset`，把跨层重分区寄存器 `NPU_REG_SHARED_SCRATCH_BANKS` 与残差融合关闭指令 `NPU_REG_FUSE_CTRL = 0` 折入下层 `prefix_regs`，以 `BURST_NEXT` 前导合并输出每层全部 `WRITE_REG` 命令字，并在流尾追加 `END` 指令。
6. **紧凑重定位表收集**：每当 `emit_reg()` 写入依赖运行期基地址的寄存器时，编译器同步向 `relocs` 列表追加 1 条 8 字节 `NpuCmdReloc` 记录；驻留于片上共享暂存区的中间特征图不产生任何重定位条目。
7. **二进制常量块拼接与模型封装**：编译器将 32 字节 `NpuCmdStreamBlobHeaderV2`、重定位表与预烘焙命令流按 8 字节对齐拼接至常量块尾部，生成 32 字节 `NpuCmdStreamPlanHeaderV2` 写入 `custom_options`，最终由打包脚本输出单算子 TFLite 模型（`build_single_op_tflite()`）或 16 字节对齐的裸机 C/C++ 头文件数组（`emit_model_header()`）。

## 编译器输入中间表示与算子类型体系

编译器在 `scripts/models/npuc_compiler.py` 中定义了三个基础输入数据类，将硬件微架构约束、网络层拓扑参数与残差融合量化参数解耦。

### 硬件目标配置数据结构（CompilerConfig）

`CompilerConfig` 刻画目标 NPU 实例的片上存储体组织与外部总线延迟，其字段取值与 RTL 参数保持一致。

| 字段名称 | 默认值 | 数据类型 | 硬件耦合含义 |
| :--- | :--- | :--- | :--- |
| `ext_read_latency` | `8` | `int` | 外部 AXI4 同步存储器首拍读延迟（周期数），直接参与权重、参数与片外激活访存惩罚计算 |
| `total_sram_bytes` | `65536` | `int` | 统一片上 SRAM 总容量（64 KiB） |
| `bank_bytes` | `8192` | `int` | 单个动态分区存储块粒度（8 KiB），派生属性 `total_banks = total_sram_bytes // bank_bytes = 8` |
| `enable_unified_sram` | `True` | `bool` | 是否启用片上共享暂存区动态分区；置 `False` 时全部中间边回退至片外 `SCRATCH_ARENA` |
| `ia_compact` | `False` | `bool` | 是否启用紧凑输入激活槽位（对应 RTL 参数 `IA_COMPACT_ENABLE = 0`），派生属性 `ia_slot_bytes` 为 `512` B（启用时为 `256` B） |
| `rhs_tile_packed` | `True` | `bool` | 权重矩阵是否采用 16×16 分块预打包布局，置位控制寄存器 `NPU_CTRL_RHS_TILE_PACKED`（bit 10） |
| `ps_force_raw` | `True` | `bool` | 部分和缓存强制采用 RAW 格式（每行 16 个 INT32，占用 64 字节） |
| `max_oa_fifo_banks` | `8` | `int` | 输出环形缓冲最大存储块上限（对应 RTL 参数 `OUT_RING_BANKS = 8`），用于限制输入复用上限 `r_cap` |

### 算子层中间表示（LayerIR）与残差融合参数（AddParams）

`LayerIR` 统一表达单层神经网络的张量几何维度、卷积步长与填充、量化零点与缩放比例、常量二进制负载以及显式存储槽位覆写。其派生字节长度属性按算子类别区分计算：对于 `LAYER_FC` 与 `LAYER_SOFTMAX`，输入字节数为 `in_h * in_c`、输出字节数为 `in_h * out_c`（其中 `in_h` 表示批行数）；对于空间二维算子，输入与输出字节数分别为 `in_h * in_w * in_c` 与 `out_h * out_w * out_c`。

在支持多分支残差网络时，`LayerIR` 提供四个可选覆写字段：`in_loc_override`、`in2_loc_override`、`out_loc_override`（格式均为 `(loc_kind, byte_offset)`，其中 `loc_kind` 取值 `"SRAM"`、`"ARENA"`、`"RELOC_IN"` 或 `"RELOC_OUT"`）以及 `scratch_banks_override`。打包脚本借此表达非线性图依赖，例如 `pack_resnet8_mobilenet_v2.py` 在构造 ResNet-8 时，先按伪随机数生成器顺序生成 `conv3`、`conv4_add1`、`conv5_skip` 权重以对齐校验基准，随后在执行序列中交换 `conv4_add1` 与 `conv5_skip` 的顺序（同理交换 `conv7_add2` 与 `conv8_skip`），确保跳跃分支先于融合加法层执行并将其输出槽位绑定至 `in2_loc_override`。

`AddParams` 专为 F1-A 卷积与残差加法融合算子（`LAYER_CONV_ADD_FUSED`）保存双路定点重缩放参数，包含 `input1_offset`、`input2_offset`、`input1_multiplier`、`input1_shift`、`input2_multiplier`、`input2_shift`、`left_shift`、`output_multiplier`、`output_shift`、`output_offset`、`activation_min` 与 `activation_max` 共 12 个整数字段。编译器在后端按硬件寄存器位宽离线拼接以下三个融合控制字（与 `drivers/dsa_cmd_stream.h` 中 `dsa_cmd_builder_emit_conv_add_fused()` 逐比特一致）：

$$\text{FUSE\_CTRL} = 1 \;\big|\; \bigl((\text{output\_offset} \ \& \ \text{0xFF}) \ll 8\bigr) \;\big|\; \bigl((\text{act\_min} \ \& \ \text{0xFF}) \ll 16\bigr) \;\big|\; \bigl((\text{act\_max} \ \& \ \text{0xFF}) \ll 24\bigr)$$

$$\text{FUSE\_ZP} = (\text{input1\_offset} \ \& \ \text{0x1FF}) \;\big|\; \bigl((\text{input2\_offset} \ \& \ \text{0x1FF}) \ll 16\bigr)$$

$$s_0 = (31 - \text{shift}_1 - \text{left\_shift}) \ \& \ \text{0x3F}, \quad s_1 = (31 - \text{shift}_2 - \text{left\_shift}) \ \& \ \text{0x3F}, \quad s_2 = (31 - \text{out\_shift}) \ \& \ \text{0x3F}$$

$$\text{FUSE\_OUT\_SHIFT} = s_0 \;\big|\; (s_1 \ll 8) \;\big|\; (s_2 \ll 16)$$

### 七类算子映射与硬件执行通路

NPUC v2 编译器支持 `CONV2D`、`DWCONV2D`、`PW_GEMM`、`CONV_ADD_FUSED`、`AVGPOOL2D`、`FC`、`SOFTMAX` 以及与平均池化共用向量空间通路的 `MAXPOOL2D`。其中，`PW_GEMM` 并非独立的 `LayerIR.kind` 枚举值，而是编译器对满足全部以下 11 项条件的 `LAYER_CONV2D` 或 `LAYER_CONV_ADD_FUSED` 自动执行的硬件通路降级优化：

$$k_h = k_w = s_h = s_w = d_h = d_w = 1,\quad p_{\text{top}} = p_{\text{left}} = 0,\quad H_{\text{out}} = H_{\text{in}},\quad W_{\text{out}} = W_{\text{in}},\quad H_{\text{out}} \cdot W_{\text{out}} \le 65535$$

满足该条件时，输入张量在内存中已是按像素连续排列的二维矩阵，编译器跳过硬件 im2col 模块（不置位 `NPU_CTRL_HW_CONV` 与 `NPU_CTRL_CFG_16BITS_IA`），直接以 8 位 `PW_GEMM` 模式驱动脉动阵列，将单层配置寄存器数由 37 个缩减至 26 个（融合层由 44 个缩减至 33 个），同时省去 16 位 im2col 步长扩展与 4 KiB im2col 缓存访问。

下表汇总各类算子的 IR 编码、执行引擎、控制寄存器标志位及不含前缀重分区指令时的基础寄存器写条数。

| 算子摘要名 | `LayerIR.kind` 编码 | 执行引擎与数据通路 | 关键 `NPU_REG_CTRL` 标志位 | 基础寄存器写条数 | 权重与常量对齐要求 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `CONV2D` | `1`（非 1×1 逐点） | 脉动阵列 + 硬件 im2col（16 位 IA） | `START \| PER_CHANNEL \| IRQ \| CFG_16BITS_IA \| HW_CONV \| [IS] \| [RHS_PACKED]` | 37 | 权重 16×16 分块、偏置、Q31 乘数/移位均 16 B 对齐 |
| `PW_GEMM` | `1`（1×1 s1 p0 降级） | 脉动阵列 8 位直接 GEMM（旁路 im2col） | `START \| PER_CHANNEL \| IRQ \| [IS] \| [RHS_PACKED]` | 26 | 权重 16×16 分块、偏置、Q31 乘数/移位均 16 B 对齐 |
| `CONV_ADD`（im2col / PW） | `7`（`LAYER_CONV_ADD_FUSED`） | 脉动阵列 + `npu_fusion_add` 在线融合 | 同 `CONV2D` 或 `PW_GEMM`，另写 7 个融合寄存器并置 `FUSE_CTRL[0]=1` | 44 / 33 | 同卷积层；次层若非融合层则折入 `FUSE_CTRL=0` |
| `DWCONV2D` | `5`（`LAYER_DWCONV2D`） | 向量计算引擎（VCE，`vop = 0`） | `START \| IRQ \| VECTOR_ENGINE \| PER_CHANNEL` | 24 | 原始深度卷积核、偏置、Q31 乘数/移位 16 B 对齐 |
| `AVGPOOL2D` / `MAXPOOL2D` | `6` / `2` | 向量计算引擎（VCE，`vop = 1` / `2`） | `START \| IRQ \| VECTOR_ENGINE` | 24 | 无权重与量化数组常量 |
| `FC` | `3`（`LAYER_FC`） | 脉动阵列 8 位直接 GEMM | `START \| IRQ \| [PER_CHANNEL] \| [IS] \| [RHS_PACKED]` | 26 | 权重 16×16 分块 16 B 对齐；逐张量量化直接写立即数 |
| `SOFTMAX` | `4`（`LAYER_SOFTMAX`） | 向量计算引擎（VCE，`vop = 10`） | `START \| IRQ \| VECTOR_ENGINE` | 6 | 256 项 Q0.31 指数查找表（1,024 B），4 B 对齐 |

对于 `SOFTMAX` 算子，编译器按硬件约定将批行数与通道深度编码进 `NPU_REG_VECTOR_LENGTH`：当 `in_h == 1` 时高 16 位填 `0`、低 16 位填 `in_c & 0xFFFF`；当 `in_h > 1` 时高 16 位填 `in_h`。

## 延迟感知 IS 与 WS 数据流代价模型

对于每个 `CONV2D`、`PW_GEMM`、`CONV_ADD_FUSED` 或 `FC` 算子，编译器调用 `solve_gemm_tiling()`，在给定输入矩阵维度 $(M, K, N) = (\text{rows}, \text{depth}, \text{cols})$、片上激活驻留标记 `(in_onchip, out_onchip)` 以及当前层可用 Scratchpad 存储块数 `scratch_banks` 的条件下，联合求解输入激活（IA）存储块数 `ia_banks`、部分和（PS）存储块数 `ps_banks`、数据流模式（权重驻留 WS 或输入驻留 IS）、复用因子 `(ia_reuse, w_reuse)` 以及部分和存储控制字 `ps_control`。

下图展示了 `phase1-c-sys` 修复后的代价模型分支结构、约束剪枝流程与三个典型层的决策数值对比。

![NPUC v2 延迟感知 IS 与 WS 数据流代价模型与决策树](figures/sw_compiler_is_ws_cost_model.png)

### 候选分块空间约束与 phase1-c-sys 修复项

在 `8 KiB` 存储块粒度（`bank_bytes = 8192`）下，`_legal_ia_banks()` 仅返回 `[1]`（当 `total_banks - scratch_banks - 1 >= 1` 时），原因是单个 8 KiB 输入激活存储块已包含 `ia_slots = 8192 / 512 = 16` 个槽位，双缓冲上限 `ia_slots // 2 = 8` 恰好匹配输出环形缓冲上限 `max_oa_fifo_banks = 8`，额外分配第 2 个 IA 存储块不会提升行复用上限 `r_cap`，反而会压缩部分和存储块数 `ps_banks = 8 - scratch_banks - ia_banks`。

针对两种数据流模式 `is_mode`（`0` 为 WS，`1` 为 IS），求解器将矩阵维度映射为脉动阵列行向维度 $s_r$ 与列向维度 $s_c$：

$$\text{WS } (\text{is\_mode}=0): \quad s_r = \text{rows},\quad s_c = \text{cols} \qquad\qquad \text{IS } (\text{is\_mode}=1): \quad s_r = \text{cols},\quad s_c = \text{rows}$$

记 16×16 阵列分块数为 $t_r = \lceil s_r / 16 \rceil$、$t_c = \lceil s_c / 16 \rceil$、$k_t = \lceil \text{depth} / 16 \rceil$。`_supported_reuses()` 生成 2 的幂次复用候选集（`r` 属于 `{1, 2, 4, 8}`，`w` 属于 `{1, 2, 4, 8, 16}`；当 `r_cap >= 25` 且非 IS 逐通道模式时额外允许 `25`），并通过支配剪枝条件 `r > 1 and sr <= (r // 2) * 16` 与 `w > 1 and sc <= (w // 2) * 16` 剔除冗余放大候选。分组数与单组行数为：

$$G_r = \left\lceil \frac{t_r}{R} \right\rceil, \quad G_c = \left\lceil \frac{t_c}{W} \right\rceil, \quad \text{rows\_grp} = \min(s_r,\, 16 R)$$

当深度块数 $k_t > 1$ 时，单组 RAW 格式部分和需要占用 $\text{payload} = \text{rows\_grp} \cdot W \cdot 16 \cdot 4 = 64 \cdot \text{rows\_grp} \cdot W$ 字节且目录行数不得超过 `PS_DIR_ROWS = 1024`。若超出当前 `ps_bytes = ps_banks * 8192` 或目录上限，则检查 16 行切片回退模式 `SLICE_16`（`ps_control = 0x07`，需满足 $64 \cdot \min(\text{rows\_grp}, 16) \cdot W \le \text{ps\_bytes}$），并计入切片惩罚项：

$$T_{\text{slice}} = \left(\left\lceil \frac{\text{rows\_grp}}{16} \right\rceil - 1\right) \cdot G_r \cdot \bigl(8 \cdot \text{rows\_grp} \cdot W + 32 \cdot t_c \cdot k_t\bigr)$$

提交 `1cb55f07`（`phase1-c-sys`）修复了初代代价模型中导致 IS 模式被系统性高估的三处失真：

1. **解除 `w_cap` 对 $t_c$ 的过早截断**：将 `w_cap` 由 `min(tc, PS_FRAME_COUNT)` 调整为 `PS_FRAME_COUNT`（`16`），使非 2 的幂次列块数（例如 $t_c = 9$ 或 $10$）得以合法匹配 $W = 16$ 而不再被迫拆分为多列组。
2. **修正 DIP 16×16 脉动阵列重叠预加载周期**：原模型为每个计算帧额外叠加 `16` 周期驻留预加载与每帧 `15` 周期排空偏斜，并对硬件卷积 IS 模式附加 `frames * 2` 移位惩罚；实际 DIP 阵列在流送 `rows_grp` 行的同时重叠预加载下一帧驻留数据，排空偏斜仅在每个 $(G_r, G_c)$ 分组边界支付一次。
3. **修正 IS 模式打包权重突发宽度**：启用 `cfg_rhs_tile_packed` 后，IS 模式的 `ia_loader` 与 WS 模式的 `weight_loader` 均连续拉取 16×16 分块打包的右矩阵数据，因此将 IS 模式等效权重突发宽度 `wt_burst_bytes` 由 `64` 字节修正为 `160` 字节（WS 保持 `256` 字节）。

### 计算周期、8 周期同步 RAM 访存惩罚与搬运掩盖判决

修复后的完整周期估算公式由计算、重量化、外部/片上访存、排空停顿与分组建立五项组成：

1. **脉动阵列与 4 KiB im2col 缓存缺失周期**：
   $$T_{\text{array}} = \max(s_r,\; 16 G_r) \cdot t_c \cdot k_t + 15 \cdot G_r G_c + T_{\text{slice}} + T_{\text{im2col\_miss}}$$
   对于启用硬件 im2col 的卷积层（`is_conv = True`）且 $k_t > 1$，单组处理的输出像素数 $\text{pos} = \min(\text{rows},\; 16 \cdot (W \text{ if IS else } R))$ 跨越的输出行数为 $\lceil \text{pos} / W_{\text{out}} \rceil$，对应输入行工作集字节数为 $F_{\text{im2col}} = \min(H_{\text{in}}, \lceil \text{pos} / W_{\text{out}} \rceil \cdot s_h) \cdot W_{\text{in}} \cdot C_{\text{in}}$。若 $F_{\text{im2col}} > 4096$，则按溢出比例估算缺失惩罚：
   $$T_{\text{im2col\_miss}} = \left\lfloor \text{rows} \cdot \text{depth} \cdot L_{\text{rounds}} \cdot \frac{F_{\text{im2col}} - 4096}{F_{\text{im2col}}} \cdot 0.5 \right\rfloor$$
   其中输入激活读取轮次 $L_{\text{rounds}}$ 在 IS 模式下等于 $G_r$，在 WS 模式下等于 $G_c$；权重读取轮次 $R_{\text{rounds}}$ 在 IS 模式下等于 $G_c$，在 WS 模式下等于 $G_r$；逐通道参数读取轮次 $P_{\text{passes}}$ 在 IS 模式下恒为 `1`，在 WS 模式下等于 $G_r$。

2. **统一重量化流水线周期与环形结果池排空停顿**：
   $$T_{\text{requant}} = 4 \cdot \text{rows} \cdot \left\lceil \frac{\text{cols}}{16} \right\rceil, \qquad T_{\text{stall}} = \begin{cases} 0, & k_t = 1 \\ \max\bigl(0,\; 4 W \cdot \text{rows\_grp} - k_t W (\text{rows\_grp} + 16)\bigr), & k_t > 1 \end{cases}$$
   `vec_requant` 每拍处理 4 个通道（16 通道消耗 4 拍）并与下一组 $K$ 维累加并行重叠；仅当 $k_t < 4$ 且重量化速率低于阵列产出速率时，$T_{\text{stall}}$ 产生正值停顿。

3. **外部 8 周期同步 RAM 访存惩罚与片上 1 周期通路**：
   权重与逐通道参数（每通道 12 字节：4 字节偏置、4 字节乘数、4 字节移位）始终驻留片外同步 RAM，8 字节宽 AXI4 总线每次突发读承受 $\text{lat} = 8$ 周期延迟：
   $$B_{\text{rhs}} = \text{cols} \cdot \text{depth} \cdot R_{\text{rounds}}, \qquad B_{\text{param}} = 12 \cdot \text{cols} \cdot P_{\text{passes}}, \qquad B_{\text{burst}} = \begin{cases} 160, & \text{IS} \\ 256, & \text{WS} \end{cases}$$
   $$T_{\text{wt}} = \left\lceil \frac{B_{\text{rhs}} + B_{\text{param}}}{8} \right\rceil + \left(\left\lceil \frac{B_{\text{rhs}}}{B_{\text{burst}}} \right\rceil + 3 \cdot P_{\text{passes}}\right) \cdot \text{lat}$$
   激活读写周期按 `in_onchip` 与 `out_onchip` 区分：片上统一 SRAM（`0xF000_0000`）享有 1 周期直通响应，无突发延迟惩罚；片外同步 RAM 读按 128 字节突发计入 $\text{lat}$ 惩罚，写按 64 字节突发计入 $\max(1, \lfloor \text{lat}/2 \rfloor) = 4$ 周期惩罚：
   $$T_{\text{act\_r}} = \begin{cases} \lceil B_{\text{lhs}} / 8 \rceil, & \text{in\_onchip} \\ \lceil B_{\text{lhs}} / 8 \rceil + \lceil B_{\text{lhs}} / 128 \rceil \cdot \text{lat}, & \text{off-chip} \end{cases}, \qquad T_{\text{act\_w}} = \begin{cases} \lceil (\text{rows} \cdot \text{cols}) / 8 \rceil, & \text{out\_onchip} \\ \lceil (\text{rows} \cdot \text{cols}) / 8 \rceil + \lceil (\text{rows} \cdot \text{cols}) / 64 \rceil \cdot 4, & \text{off-chip} \end{cases}$$
   其中硬件卷积层 $B_{\text{lhs}} = H_{\text{in}} W_{\text{in}} C_{\text{in}} \cdot L_{\text{rounds}}$，直接矩阵乘层 $B_{\text{lhs}} = \text{rows} \cdot \text{depth} \cdot L_{\text{rounds}}$。

4. **分组建立开销、计算-搬运掩盖判断与字典序择优**：
   $$T_{\text{setup}} = 16 G_r G_c + \begin{cases} 12 G_r, & \text{per\_channel} \land \text{IS} \\ 12 G_r \lceil \text{cols} / 16 \rceil, & \text{per\_channel} \land \text{WS} \\ 0, & \text{per\_tensor} \end{cases}$$
   $$T_{\text{total}} = \max\Bigl(\max(T_{\text{array}},\, T_{\text{requant}}),\; T_{\text{wt}} + T_{\text{act\_r}} + T_{\text{act\_w}}\Bigr) + T_{\text{stall}} + T_{\text{setup}}$$
   上式的外层 $\max(\cdot)$ 即为硬件双缓冲数据搬运掩盖判断条件：当 $T_{\text{mem}} = T_{\text{wt}} + T_{\text{act\_r}} + T_{\text{act\_w}} \le \max(T_{\text{array}}, T_{\text{requant}})$ 时，外部与片上搬运被计算或重量化完全掩盖（计算受限）；反之则由访存时间主导（访存受限）。求解器严格优先选用非切片 RAW 方案（`best_raw`），仅当无合法 RAW 解时回退至 `best_sliced`；同类别内按四元组 `(est_cycles, is_mode, frames, -ps_banks)` 的字典序选取最小值。

### MobileNetV1 与 ResNet-8 典型层代价计算数值示例

以下选取 `pack_resnet8_mobilenet_v2.py` 在默认配置（`ext_read_latency = 8`）下编译的三层真实算子，逐项代入上述公式验证 IS 与 WS 的切换边界。

#### 示例一：ResNet-8 `L01 conv1`（计算受限，编译器选定 IS）

该层为 3×3 步长 1 卷积，形状 `32×32×16 → 32×32×16`，即 $\text{rows}=1024$、$\text{depth}=144$（$k_t=9$）、$\text{cols}=16$，片上输入至片上输出，`sc=4, ia=1, ps=3`（`ps_bytes = 24,576` B）。

- **最优 WS 候选（$R=8, W=1, G_r=8, G_c=1, s_r=1024, t_c=1$）**：
  - $T_{\text{array}} = \max(1024, 16 \times 8) \times 1 \times 9 + 15 \times 8 \times 1 = 9216 + 120 = 9336$ 周期（4 KiB im2col 缓存内 4 行工作集为 $4 \times 32 \times 16 = 2048 \le 4096$ B，缺失为 0）。
  - $T_{\text{requant}} = 4 \times 1024 \times 1 = 4096$ 周期。
  - 访存项：$R_{\text{rounds}} = G_r = 8$ 使权重被重读 8 轮，$B_{\text{rhs}} = 16 \times 144 \times 8 = 18432$ B，$B_{\text{param}} = 12 \times 16 \times 8 = 1536$ B，故 $T_{\text{wt}} = \lceil 19968/8 \rceil + (\lceil 18432/256 \rceil + 24) \times 8 = 2496 + 768 = 3264$ 周期；片上读写 $T_{\text{act\_r}} = T_{\text{act\_w}} = 16384 / 8 = 2048$ 周期，$T_{\text{mem}} = 7360 < 9336$（搬运被计算掩盖）。
  - $T_{\text{setup}} = 16 \times 8 \times 1 + 12 \times 8 \times 1 = 224$ 周期，$T_{\text{stall}} = 0$。
  - **WS 总周期**：$T_{\text{total}} = 9336 + 0 + 224 = \mathbf{9,560}$ 周期。
- **最优 IS 候选（$R=1, W=16, G_r=1, G_c=4, s_r=16, t_c=64$）**：
  - $T_{\text{array}} = \max(16, 16 \times 1) \times 64 \times 9 + 15 \times 1 \times 4 = 9216 + 60 = 9276$ 周期（工作集为 8 行即 $8 \times 32 \times 16 = 4096$ B，刚好不溢出）。
  - 访存项：$R_{\text{rounds}} = G_c = 4$ 且 $P_{\text{passes}} = 1$，$B_{\text{rhs}} = 9216$ B，$B_{\text{param}} = 192$ B，$T_{\text{wt}} = 1176 + (\lceil 9216/160 \rceil + 3) \times 8 = 1176 + 488 = 1664$ 周期；$T_{\text{mem}} = 1664 + 2048 + 2048 = 5760 < 9276$。
  - $T_{\text{setup}} = 16 \times 1 \times 4 + 12 \times 1 = 76$ 周期，$T_{\text{stall}} = 0$。
  - **IS 总周期**：$T_{\text{total}} = 9276 + 0 + 76 = \mathbf{9,352}$ 周期（比 WS 节省 208 周期，选定 IS）。

#### 示例二：MobileNetV1 `L06 Conv1x1`（访存受限，编译器选定 IS）

该层经逐点降级为 `PW_GEMM`，形状 `24×24×32 → 24×24×32`，即 $\text{rows}=576$、$\text{depth}=32$（$k_t=2$）、$\text{cols}=32$，片上输入至片上输出，`sc=6, ia=1, ps=1`（`ps_bytes = 8,192` B）。由于仅余 1 个 PS 存储块，WS 最大仅能取 $R=4, W=2$（`payload = 64 × 2 × 64 = 8,192` B），IS 最大取 $R=2, W=4$（`payload = 32 × 4 × 64 = 8,192` B）。

- **最优 WS 候选（$R=4, W=2, G_r=9, G_c=1$）**：
  - $T_{\text{array}} = 576 \times 2 \times 2 + 15 \times 9 = 2439$ 周期；$T_{\text{requant}} = 4 \times 576 \times 2 = 4608$ 周期。
  - 访存项：$B_{\text{rhs}} = 32 \times 32 \times 9 = 9216$ B，$B_{\text{param}} = 12 \times 32 \times 9 = 3456$ B，$T_{\text{wt}} = 1584 + (36 + 27) \times 8 = 2088$ 周期；$T_{\text{act\_r}} = T_{\text{act\_w}} = 18432 / 8 = 2304$ 周期；$T_{\text{mem}} = 6696 > 4608$（访存受限）。
  - 因 $k_t = 2 < 4$，环形排空停顿 $T_{\text{stall}} = \max(0, 4 \times 2 \times 64 - 2 \times 2 \times (64+16)) = 512 - 320 = 192$ 周期；$T_{\text{setup}} = 16 \times 9 + 12 \times 9 \times 2 = 360$ 周期。
  - **WS 总周期**：$T_{\text{total}} = 6696 + 192 + 360 = \mathbf{7,248}$ 周期。
- **最优 IS 候选（$R=2, W=4, G_r=1, G_c=9$）**：
  - $T_{\text{array}} = 32 \times 36 \times 2 + 15 \times 9 = 2439$ 周期；$T_{\text{requant}} = 4608$ 周期。
  - 访存项：$P_{\text{passes}} = 1$ 使 $B_{\text{param}}$ 由 3,456 B 降至 384 B，$T_{\text{wt}} = \lceil 9600/8 \rceil + (\lceil 9216/160 \rceil + 3) \times 8 = 1200 + 488 = 1688$ 周期；$T_{\text{mem}} = 1688 + 2304 + 2304 = 6296 > 4608$。
  - $T_{\text{stall}} = \max(0, 4 \times 4 \times 32 - 2 \times 4 \times (32+16)) = 512 - 384 = 128$ 周期；$T_{\text{setup}} = 16 \times 9 + 12 \times 1 = 156$ 周期。
  - **IS 总周期**：$T_{\text{total}} = 6296 + 128 + 156 = \mathbf{6,580}$ 周期（比 WS 节省 668 周期，选定 IS）。

#### 示例三：MobileNetV1 `L12 Conv1x1`（通道宽于像素，编译器切回 WS）

进入网络深层后，特征图空间尺寸缩小至 `6×6` 而通道拓宽至 `128`，即 $\text{rows}=36$、$\text{depth}=64$（$k_t=4$）、$\text{cols}=128$，且动态重分区已释放存储块至 `sc=3, ia=1, ps=4`（`ps_bytes = 32,768` B），WS 与 IS 均可单组完成（$G_r = G_c = 1$）。

| 对比指标 | 最优 WS 候选（$R=4, W=8, G_r=1, G_c=1$） | 最优 IS 候选（$R=8, W=4, G_r=1, G_c=1$） | 差异原因说明 |
| :--- | :--- | :--- | :--- |
| 脉动阵列周期 $T_{\text{array}}$ | `1,167`（$36 \times 8 \times 4 + 15$） | `1,551`（$128 \times 3 \times 4 + 15$） | $36$ 非 16 整数倍，IS 列块补齐 $t_c=3$（等效 48 像素）降低阵列利用率 |
| 权重与参数周期 $T_{\text{wt}}$ | `1,496`（$1216 + (32 + 3) \times 8$） | `1,656`（$1216 + (52 + 3) \times 8$） | $B_{\text{rhs}}=8192$ B 下，WS 256 B 突发仅 32 次，IS 160 B 突发需 52 次 |
| 激活片上读写 $T_{\text{act\_r}} + T_{\text{act\_w}}$ | `288 + 576 = 864` | `288 + 576 = 864` | 两者均单轮读写片上 SRAM，耗时一致 |
| 访存主导周期 $T_{\text{mem}}$ | `2,360`（主导项） | `2,520`（主导项） | 两者均处于访存受限区间，$T_{\text{stall}} = 0$（$k_t = 4$） |
| 分组建立开销 $T_{\text{setup}}$ | `112`（$16 + 12 \times 8$） | `28`（$16 + 12 \times 1$） | IS 仅服务 1 个行组，建立开销少 84 周期，但不足以抵消 160 周期突发差距 |
| **模型估算总周期 $T_{\text{total}}$** | **`2,472`（选定 WS）** | `2,548` | **WS 净省 76 周期，深层网络自动由 IS 切换至 WS** |

## 统一 64 KiB 片上 SRAM 动态分区与安全反向地址重叠

硬件片上统一 SRAM 总计 `65,536` 字节，由 8 个 `8,192` 字节（8 KiB）存储块构成，通过寄存器 `NPU_REG_SHARED_SCRATCH_BANKS`（偏移 `0x118`）在运行期动态切分给片上共享暂存区（Scratchpad，高地址侧 `sc` 块）、输入激活缓存（`ia` 块）与部分和缓存（`ps` 块），满足存储块守恒约束：

$$sc + ia + ps = 8, \qquad 0 \le sc \le 6, \qquad ia \ge 1, \qquad ps \ge 1$$

为矩阵算子至少保留 1 个 IA 存储块与 1 个 PS 存储块，片上共享暂存区的最大合法容量被限定为 `max_scratch_banks = 6`（即 **48 KiB 规则**，`max_scratch_bytes = 49,152` B）。

下图上半部分展示了 MobileNetV1 在 64 KiB 存储体上的三阶段动态配额演变与 L2 安全反向重叠排布，下半部分展示了常量块与重定位修补路径。

![统一 64 KiB 片上 SRAM 跨层动态分区与 NPUC v2 常量块重定位布局](figures/sw_compiler_sram_lifecycle_reloc.png)

### 三模式激活槽位分配与 48 KiB 安全反向重叠数学条件

`compile_graph_v2()` 按优先级依次采用三种激活槽位规划路径：

1. **显式 DAG 覆写模式（`has_dag_overrides`）**：当任意层配置了 `in_loc_override`、`in2_loc_override` 或 `out_loc_override` 时（ResNet-8 与 MobileNetV1 均采用此路径），编译器直接依据每层所有片上活跃张量的最大结束地址高水位 `hw` 计算 `layer_scratch_banks[i] = min(6, ceil(hw / 8192))`（若该层指定了 `scratch_banks_override` 则直接采用指定值），并统计片外 `ARENA` 峰值字节数。
2. **自动互不重叠乒乓模式**：若无显式覆写且奇偶边最大 64 字节对齐尺寸之和 `disjoint_total = align64(even_max + odd_max) <= 49,152`，则将偶数边分配至 `slot_a = 0`、奇数边分配至 `slot_b = align64(even_max)`，逐层按活跃输入与输出的高水位求解 `layer_scratch_banks[i]`。MNIST CNN 全部 7 层落入此路径，最大活跃高水位不超过 8 KiB，故全程仅占用 `sc = 1`、`ia = 1`、`ps = 6`。
3. **贪心分配与安全反向重叠回退模式**：当 `disjoint_total > 49,152` 时，编译器逐边尝试互不重叠放置；若单层输入与输出字节数之和超出 48 KiB，则调用 `_min_overlap_footprint(layer)` 校验是否可在 48 KiB 内安全反向重叠（输出从 `0x0000` 向高地址顺序写入，输入放置在尾端高偏移区 `prev_off >= align64(ovl - prev_sz)`，确保写指针永不追及尚未读取的输入像素），仍无法容纳时才将该边溢出至片外 `ARENA`。

`_min_overlap_footprint()` 针对空间算子与卷积算子分别给出保守安全覆盖足迹：

- **VCE 空间算子（`DWCONV2D`、`AVGPOOL2D`、`MAXPOOL2D`）**：当输出为全局 1×1 池化时禁止重叠（返回 $A_{\text{in}} + A_{\text{out}}$）；否则取有效光环行数 $h_{\text{halo}} = \max(1, k_h - p_{\text{top}})$，通道对齐安全余量 $M_{\text{vce}} = \lceil ((h_{\text{halo}} W_{\text{in}} + k_w + 4) C_{\text{in}} + 256) / C_{\text{in}} \rceil \cdot C_{\text{in}}$，总足迹为 $\max(A_{\text{in}}, A_{\text{out}}) + M_{\text{vce}}$。
- **卷积算子（`CONV2D`、`CONV_ADD_FUSED`）**：IS 模式下仅当 $G_r = 1$（即所有输出通道可在单行组完成）才允许重叠，分组像素数 $P_{\text{grp}} = 16$；WS 模式下 $P_{\text{grp}} = 16 R$。对于 1×1 卷积，安全余量 $M_{\text{conv}} = P_{\text{grp}} C_{\text{in}} + 256$；对于非 1×1 卷积，额外行数 $e = \lceil P_{\text{grp}} / W_{\text{out}} \rceil \cdot s_h + (k_h - 1)$，安全余量 $M_{\text{conv}} = e \cdot W_{\text{in}} C_{\text{in}} + 256$，总足迹为 $\max(A_{\text{in}}, A_{\text{out}}) + M_{\text{conv}}$。

以 MobileNetV1 的 `L2_Conv1x1`（`48×48×8 → 48×48×16`，1×1 步长 1）为例：输入占 `18,432` B（18 KiB），输出占 `36,864` B（36 KiB），两者之和为 54 KiB，超出 48 KiB 上限。打包脚本将前一层 `L1_DW3x3` 的输出（即 L2 输入）写入 `SRAM + 0x7800`（覆盖 `0x7800..0xBFFF`，顶端恰为 48 KiB），并将 L2 输出写入 `SRAM + 0x0000`（覆盖 `0x0000..0x8FFF`）。虽然两者在 `0x7800..0x8FFF` 存在 6 KiB 地址重叠，但由于输入每像素占 8 B、输出每像素占 16 B，在任意已写出像素位置 $p \in [0, 2304)$，写指针位于 $16p$ 而对应读指针位于 $30720 + 8p$，两者间距满足 $30720 - 8p \ge 12288$ B（远超单组 `16 × 8 + 256 = 384` B 余量），从而在 48 KiB 内以零片外溢出完成计算。

### 跨层存储体配额演变与自动重分区同步机制

下表对比 ResNet-8 与 MobileNetV1 在整个推理周期中的动态分区演变规律。

| 模型与层区间 | 活跃特征图高水位 | `sc / ia / ps` 配额 | `ps_rows_cap`（行） | 重分区触发位置与编译器策略 |
| :--- | :--- | :--- | :--- | :--- |
| ResNet-8 `L00` | `16 KiB`（输出 `0x0000`） | `2 / 1 / 5` | `640` | 首层折入 `0x118 = 2` |
| ResNet-8 `L01..L04`（Stage 1 与 Stage 2 过渡） | `32 KiB`（`0x0000` 与 `0x4000`） | `4 / 1 / 3` | `384` | `L01` 前缀写 `0x118 = 4`，保留残差旁路常驻片上 |
| ResNet-8 `L05..L07`（Stage 2 主体与 Stage 3 过渡） | `24 KiB`（三槽各 8 KiB） | `3 / 1 / 4` | `512` | `L05` 前缀写 `0x118 = 3`，释放 1 块归还 PS |
| ResNet-8 `L08..L11`（Stage 3 主体与分类头） | `12 KiB`（三槽各 4 KiB） | `2 / 1 / 5` | `640` | `L08` 前缀写 `0x118 = 2`；`L09`/`L11` 为 VCE 层沿用 `sc=2` |
| MobileNetV1 `L00..L07`（高分辨率前段） | `48 KiB`（含 L2 安全重叠） | `6 / 1 / 1` | `128` | `L00` 前缀写 `0x118 = 6`，以 48 KiB 规则零溢出容纳 48×48 特征图 |
| MobileNetV1 `L08..L11`（12×12 中段） | `28.5 KiB`（`0x6000` 至 `0x0000`） | `4 / 1 / 3` | `384` | `L08` 自动收缩至 `sc=4`，PS 扩容至 3 块 |
| MobileNetV1 `L12..L29`（6×6 至 1×1 深段） | `20.5 KiB`（`0x4000` 与 `0x0000`） | `3 / 1 / 4` | `512` | `L12` 自动收缩至 `sc=3`，PS 扩容至 4 块并驱动 `L12..L26` 切入 WS |

关于重分区栅栏的插入，代码库同时提供两套互补机制：

1. **离线编译器隐式栅栏与前缀折入（`npuc_compiler.py`）**：由于任何前驱层的最后一条指令都是写入 `NPU_REG_CTRL` 且 `START = 1`，硬件 `npu_cmd_fetcher` 在译码到 `cmd_is_start = 1` 后必定进入 `ST_WAIT_NPU` 并持续等待 `!i_npu_busy && i_npu_sa_ready && i_core_axi_idle && !i_npu_start_pending` 全部成立后才分发下一层命令。因此，离线编译器无需再发射独立的 `WAIT_IDLE` 指令，而是当 `cur_scratch_banks != sc_banks` 时直接将 `(NPU_REG_SHARED_SCRATCH_BANKS, sc_banks)` 压入下一层的 `prefix_regs`（同时对 `VCE` 层采用防抖规则：若 `sc_banks < cur_scratch_banks` 则保持当前 `sc_banks` 不收缩，避免无意义的寄存器写）。当上一层为融合层且当前层非融合层时，编译器同样将 `(NPU_REG_FUSE_CTRL, 0)` 折入 `prefix_regs`，与下一层配置合并在单次 `BURST_NEXT` 突发中提交。
2. **驱动层显式栅栏接口（`drivers/dsa_cmd_stream.h`）**：对于手写裸机命令流或运行期动态拼接场景，`dsa_cmd_builder_emit_sram_scratch_banks(b, scratch_banks, ia_banks, emit_wait_idle)` 提供显式 `emit_wait_idle` 开关，按需依次压入 `WAIT_IDLE`（操作码 `1`，编码 `0x4000_0000_0000_0000`）、`NPU_REG_SHARED_SCRATCH_BANKS` 写指令及可选的 `NPU_REG_IA_BANKS` 写指令，确保在任何非启动边界安全执行存储体重映射。

## 本地 SRAM 快速通路地址生成、BURST_NEXT 合并与重定位二进制封装

### 0xF000_0000 本地 SRAM 快速通路地址生成

编译器在 `resolve_loc()` 中将四类张量位置统一映射为 `(imm_val, reloc_kind, reloc_off, summary_str)` 四元组：

- **`SRAM` 槽位**：直接生成固定 32 位地址 `SCRATCHPAD_BASE + off = 0xF000_0000 + off`，并返回 `reloc_kind = None`。该地址被直接固化在 `NPU_REG_LHS_BASE`、`NPU_REG_DST_BASE`、`NPU_REG_CONV_INPUT_BASE` 或 `NPU_REG_FUSE_RHS_BASE` 命令字的低 32 位中。执行期硬件 `npu_local_sram_router` 识别高 4 位 `0xF` 后将事务直接路由至片上统一 SRAM（1 周期响应），完全绕过外部 AXI4 总线，且运行期无需对其执行任何地址重定位。
- **`RELOC_IN` / `RELOC_OUT` / `ARENA` 槽位**：命令字低 32 位填占位值 `0`，同时返回对应的 `RELOC_GRAPH_IN (0)`、`RELOC_GRAPH_OUT (1)` 或 `RELOC_SCRATCH_ARENA (3)` 与字节偏移 `off`，交由运行期修补。

### BURST_NEXT 连续命令字合并与硬件预取协同

编译器在发射每一层寄存器配置前，先计算该层总寄存器写条数 $N_{\text{reg}} = N_{\text{base}} + |\text{prefix\_regs}|$，并发射 1 条 `BURST_NEXT` 前导命令字（操作码 `3`，编码 `0xC000_0000_0000_0000 | (N_reg & 0xFF)`），紧随其后连续排列 $N_{\text{reg}}$ 条 `WRITE_REG` 命令字（以写 `NPU_REG_CTRL` 启动位收尾）。以 ResNet-8 `L01 conv1`（`CONV2D` 且触发 `sc=2 -> 4` 重分区）为例，其命令块由 `1` 条 `BURST_NEXT(38)` + `1` 条 `0x118 = 4` + `37` 条卷积配置构成，共 `39` 条命令字。

在 `phase1-c-sys` 引入 64×64 位分布式 RAM（LUTRAM）预取 FIFO 后，`npu_cmd_fetcher.sv` 每次 AXI4 突发读自动拉取 `min(fetch_rem_q, max_4kb_cmds, 64)` 条命令（32 位总线为 32 条）：当前层命令直通写入寄存器接口，同突发内属于后续层的命令自动存入预取 FIFO 并在 `ST_EXEC` 状态以每周期 1 条、零 AXI 读延迟的速率发射。硬件在批量预取模式下将 `BURST_NEXT` 作为单拍空操作跳过，使同一份 NPUC v2 预烘焙命令流同时兼容无 FIFO 与带预取 FIFO 两类提取器实现。

### 权重预处理、重定位表与常量二进制块布局

编译器在 `compile_graph_v2()` 中构建单一连续字节数组 `blob`，其内部按以下严格对齐顺序组织：

1. **算子常量数据区（位于 `blob` 低偏移区）**：
   - 卷积与全连接权重经 `pack_rhs_weights_s8()` 由行主序 `[rows, depth]` 重排为 `[ceil(rows/16), ceil(depth/16), 16, 16]` 的分块布局（非 16 整数倍边界补零），按 **16 字节对齐** 追加至 `blob`；深度卷积核直接按 16 字节对齐追加。
   - INT32 偏置数组、经 `quantize_multiplier()` 生成的逐通道 Q31 乘数数组与移位数组均按 **16 字节对齐** 追加；`FC` 层若为逐张量量化（`per_channel == 0`），则直接将乘数与移位作为 32 位立即数写入 `NPU_REG_Q_MULT` 与 `NPU_REG_Q_SHIFT`，不占用 `blob` 空间。
   - `SOFTMAX` 层的 256 项 Q0.31 指数查找表（`1,024` 字节）通过 `populate_softmax_vce_table()` 复现 `gemmlowp` 五次多项式与 7 级桶形移位定点指数算法生成，按 **4 字节对齐** 追加至 `blob`。
2. **NPUC v2 尾部负载区（起始偏移 `blob_header_off` 按 8 字节对齐）**：
   - **`NpuCmdStreamBlobHeaderV2`（32 字节，`<8I`）**：依次为 `magic (0x4E505543)`、`version (2)`、`num_layers`、`num_cmds`、`num_relocs`、`reloc_off (32)`、`cmd_off (align8(32 + 8 * num_relocs))`、`scratch_bytes`。
   - **`NpuCmdReloc[num_relocs]`（每条 8 字节，`<HBBI`）**：依次为 `uint16_t cmd_idx`、`uint8_t target_kind`、`uint8_t reserved (0)`、`uint32_t offset`。
   - **`uint64_t cmd_words[num_cmds]`（每条 8 字节，`<Q`）**：完整预烘焙 64 位 Plan C 硬件命令流，以 `END`（`0x8000_0000_0000_0000`）结尾。
3. **顶层计划头 `NpuCmdStreamPlanHeaderV2`（32 字节，`<8I`）**：独立存放于 TFLite 自定义算子 `NPU_CMD_STREAM` 的 `custom_options` 字段（或裸机头文件的 `g_model_custom_opt` 数组），记录 `magic`、`version`、`num_layers`、`scratch_bytes`、`blob_header_off`、`num_cmds`、`num_relocs` 与能力标志 `flags`（bit 0 为 `FLAG_V2_UNIFIED_SRAM`，bit 1 为 `FLAG_V2_RHS_TILE_PACKED`）。

在运行期，`drivers/tflm/npu_cmd_stream_op.cc` 中的 `PrepareV2()` 校验双层头部一致性，拷贝 `cmd_words` 至 8 字节对齐可写缓存，随后单遍扫描 `NpuCmdReloc` 表：对 `RELOC_WEIGHTS_BLOB` 与 `RELOC_SCRATCH_ARENA` 立即调用 `dsa_cmd_patch_data()` 永久回填 `base + offset`；对 `RELOC_GRAPH_IN` 与 `RELOC_GRAPH_OUT` 登记至修补列表（各支持最多 8 处），在 `Eval()` 或单算子快速入口 `FastInvoke()`（通过 `TryInitFastInvoke()` 绑定并绕过 `MicroInterpreter::Invoke()` 调度框架）中仅当输入输出指针变化时增量修补，随后调用 `dsa_cmd_stream_execute()` 启动硬件执行。

### 三类基准模型离线编译产物统计

在默认配置（`ext_read_latency = 8`，`64 KiB` 统一 SRAM，`8 × 8 KiB` 存储块）下运行 `pack_mnist_cnn_cmd_stream.py` 与 `pack_resnet8_mobilenet_v2.py` 得到的精确编译产物规模如下表所示。

| 模型名称 | 算子层数 | 预烘焙命令数与体积 | 重定位条目数与体积 | 常量块总大小（`npu_const_blob`） | 片外临时区（`offchip_scratch`） | 典型数据流分布 |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| MNIST CNN | 7 | `189` 条（`1,512` B） | `20` 条（`160` B） | `56,656` B | `0` B | 2 层 `CONV2D` 选 IS，2 层 `FC` 选 WS，3 层 VCE |
| ResNet-8（CIFAR-10） | 12 | `430` 条（`3,440` B） | `42` 条（`336` B） | `86,728` B | `0` B | 6 层 `CONV2D`/`CONV_ADD` 选 IS，4 层选 WS，2 层 VCE |
| MobileNetV1（VWW） | 30 | `777` 条（`6,216` B） | `114` 条（`912` B） | `253,152` B | `0` B | 前中段 `L00..L10` 选 IS，深段 `L12..L28` 选 WS，15 层 VCE |
