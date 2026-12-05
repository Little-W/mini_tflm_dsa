# AXI64 算子瓶颈：内存带宽、窗口返回与部分和调度

## 1. 测量条件与数据来源

本文分析最终独立算子测试中的长 Dense、步长为 1 的 DW，以及 `32×32×16` 输入、16 个输出通道的普通卷积。Dense 已接近当前外部读带宽上限；两个空间算例的主要限制位于共享缓存的窗口返回及后续计算调度。

两侧均使用 64 位外部 AXI 数据总线、最多 256 拍的突发和 4 KiB 地址边界。外部内存采用同步寄存读取，每个 AR 请求独立计算首拍期限：通道空闲且接收方就绪时，首个 R 握手比 AR 握手晚 8 周期；同一突发连续每周期返回一拍，已经成熟的下一请求可以在上一突发末拍后的下一周期返回。读请求上限为 4 个。两侧主要数据 RAM 均为 65,536 B；NPU 的容量包含 4,096 B 共享窗口缓存，Gemmini 为 32 KiB scratchpad 和 32 KiB accumulator。

两侧矩阵阵列均为 `16×16`，名义峰值为每周期 256 个 MAC。NPU 矩阵操作数内部位宽为 16 位，Gemmini 为 8 位；NPU 的 DW 引擎有 8 个乘法器。本文的 MAC 数采用一次乘加记作一个 MAC。

完整配置、每项计数和输出一致性结果见 [axi64_operators_sync8.json](axi64_operators_sync8.json) 的 `conditions`、`gemm` 和 `convolution`。原始结果为：

- [NPU GEMM summary.json](../../measurements/axi64/sync_latency8/npu_gemm/summary.json)。
- [NPU Conv/DW summary.json](../../measurements/axi64/sync_latency8/npu_conv/summary.json)。
- [Gemmini GEMM results.json](../../measurements/axi64/sync_latency8/gemmini_gemm_results/results.json)。
- [Gemmini 原生 Conv/DW results.json](../../measurements/axi64/sync_latency8/gemmini_conv_native/results.json)。
- [Gemmini 独立 Im2Col results.json](../../measurements/axi64/sync_latency8/gemmini_conv_im2col/results.json)。

本次 NPU 测量版本由仓库提交 `991680c3ba8abbceda80391f4dcce450e729a5a6`、构建清单记录的逐文件 SHA-256 和仿真二进制 SHA-256 共同标识。Gemmini 使用 `dwconv/gemmini-dwconv` 的提交 `4a33b75f975297e309847f41f81f4c0f8b20b81d`；2048 B DMA 完成计数的适配及其源文件摘要记录在比较 JSON 的 `conditions.gemmini_source_adaptations`。

| 文件 | SHA-256 |
| --- | --- |
| 比较 JSON | `78073eaf3d527deab01e7e197f16e8e9a11aead97bd3fc22f8c83dd7c00bb203` |
| [NPU GEMM 构建清单](../../measurements/axi64/sync_latency8/npu_gemm/sim/build.json) | `65eb4d64182f37aa252e31db161b5d2ea5a32098c2a1fda772a5ac551efb7b01` |
| [NPU Conv/DW 构建清单](../../measurements/axi64/sync_latency8/npu_conv/sim/build.json) | `c3b0be86d0929ef29818c4402bd009db5dd81aae12dfbcb81469675b17e207c9` |
| [Gemmini 构建清单](../../measurements/axi64/sync_latency8/gemmini_build/generated_sp32_acc32_axi64_spdelay1/build_manifest.json) | `0677596789b4419f809fd20ddab8d2667ca00ce7538a6c36f2bacb33cfd1dedc` |

上述构建清单中的硬件源文件是下文源码行号的版本依据。

## 2. 三个算例的实际结果

| 算例 | NPU 周期 | Gemmini 周期 | Gemmini / NPU | NPU 读字节数 | Gemmini 读字节数 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Dense，`M=1, N=64, K=784` | 6,500 | 7,822 | 1.203385× | 51,216 | 52,560 |
| DW，`48×48×8, 3×3, stride=1` | 44,025 | 34,438 | 0.782237× | 18,600 | 31,456 |
| Conv，`32×32×16 → 32×32×16, 3×3` | 57,409 | 25,582 | 0.445610× | 33,952 | 31,808 |

表中空间算例使用 Gemmini 原生卷积或原生 DW 调度。该分支也包含独立 Im2Col 实现；同一个普通卷积通过独立 Im2Col 通路实测为 58,908 周期，对应 NPU 加速比 1.026111×。原生卷积的 25,582 周期是该算例更快的 Gemmini 结果，其 `independent_im2col_requests` 为 0。

NPU 周期从接受 `calc_start` 到全部 AXI 响应完成后的 `done_valid`。Gemmini 主表从第一条计时配置命令到最后 fence 和全部 AXI 响应完成。另外，长 Dense 从 Gemmini 第一条循环启动命令计时为 7,811 周期，仍有 `7811 / 6500 = 1.201692×`；达到 1.2× 所允许的 NPU 整数周期上限为 6,509。

## 3. Dense：3.015% 的矩阵峰值利用率与 98.492% 的读带宽利用率

长 Dense 的有效 MAC 数为：

\[
Q_{\mathrm{MAC}}=1\times64\times784=50,176.
\]

以完整 6,500 周期计算：

\[
P_{\mathrm{actual}}=50,176/6,500=7.719385\ \mathrm{MAC/cycle},
\]

\[
U_{\mathrm{array}}=50,176/(6,500\times256)=3.015385\%.
\]

该形状只有一个输入向量，每个权重只贡献一次 MAC。冷启动读取包括 50,176 B 权重、784 B 输入和 256 B 偏置，共 51,216 B。64 位总线每周期最多返回 8 B，因此仅这些读数据需要：

\[
T_{\mathrm{read,min}}=51,216/8=6,402\ \mathrm{cycles}.
\]

实际 6,402 个 R 拍从周期 20 连续返回到周期 6,421，区间长度恰好为 6,402。区间内 R 拍利用率为 100%，以完整任务时间计算的读带宽利用率为：

\[
U_{\mathrm{read}}=6,402/6,500=98.492308\%.
\]

实际读带宽是每周期 7.879385 B。按本次全部冷启动读数据计算，算术强度为 `50176 / 51216 = 0.979694 MAC/B`，外部读带宽对应的 MAC 上限约为每周期 7.837551 个。实测每周期 7.719385 个 MAC 已达到这个上限的 98.492%。矩阵阵列的 256 MAC/cycle 峰值在这个单向量、权重冷读场景下缺少相应的输入数据供应。

NPU 的输出为 64 B，共 8 个 W 拍；AXI 读写使用独立通道，部分写回已与读取重叠。不能将 8 个写拍全部加在 6,402 个读拍之后作为必需下界。实际最后 R、最后 W、最后 B 和任务完成周期分别为 6,421、6,496、6,497 和 6,500。

Gemmini 同一算例读取 6,570 拍，从周期 34 到 7,682，读区间长 7,649 周期，其中 1,079 周期没有 R 握手。两者完整任务的 1,322 周期差可以按实际计数分解：

\[
7,822-6,500=
\underbrace{(6,570-6,402)}_{168\text{ 个额外读拍}}+
\underbrace{(7,649-6,570)}_{1,079\text{ 个读区间空闲周期}}+
\underbrace{[(7,822-7,649)-(6,500-6,402)]}_{75\text{ 个区间外周期}}.
\]

NPU 与 Gemmini 分别发出 258 和 791 个 AR 请求，均观察到最多 4 个读请求在途。NPU 的连续读响应和控制重叠使它在较低的阵列峰值利用率下仍取得更短的任务时间。这里的读空闲周期分解是时序统计，不将每个空闲周期单独归因于某一个模块。

数据位置为比较 JSON 的 `gemm[name=model_m1_n64_k784]`，其中 `npu.timing`、`gemmini.timing`、`read_beats` 和 `read_requests` 给出上述实测量。

## 4. DW：命中率已经很高，窗口返回宽度限制 8 个 PE

### 4.1 有效计算与窗口返回下界

`48×48×8`、`3×3`、padding 为 1 的 DW，按包含补零项的卷积定义计数，共有 165,888 个 MAC。引擎跳过图像范围外的 tap；一个维度上的有效邻接位置总数为 `3×48−2=142`，因此实际非补零 tap 向量有：

\[
142^2=20,164,
\]

每个向量有 8 个通道，实际有效 MAC 为 `20164×8=161312`。这与 `vector_compute=20164` 一致。8 个 PE 全速执行这些 MAC 的下界是 20,164 周期。

当前 `win_rsp_data[4]` 每次返回 4 个已经扩展为 16 位的输入元素，8 通道需要两次返回。因此共享窗口通路存在更强的下界：

\[
T_{\mathrm{window,min}}=161,312/4=40,328\ \mathrm{cycles}.
\]

这一下界已经高于 Gemmini 的 34,438 周期。当前 44,025 周期中，窗口返回下界占 91.6025%；其余 3,697 周期包含启动、补零位置推进、请求或计算交接以及输出阶段等开销。8 个 PE 按实际非补零 MAC 计算的利用率为 45.8012%；使用包含补零项的逻辑 MAC 数时为 47.1005%。

源文件 [vector_engine.sv](../rtl/npu/conv/vector_engine.sv) 第 7 行定义 8 个 PE，第 34、35 行定义 4 元素响应；第 179 至 195 行跳过图像范围外的请求，第 631 至 637 行接收窗口数据，第 727 至 753 行控制 tap 计算和输入组切换。

### 4.2 命中率与外部流量

最终计数为 40,326 次需求命中、2 次需求缺失：

\[
H=40,326/(40,326+2)=99.995041\%.
\]

该命中率在需求请求被接受时统计，预取已完成的缓存行会使后来的需求请求命中。统计定义见 [conv_read_cache.sv](../rtl/npu/dma/cache/conv_read_cache.sv) 第 521、522 行和第 780 至 786 行。

原图只从外部读取 18,432 B，恰好等于输入张量大小。加入 72 B 权重、32 B 偏置和两张各 32 B 的量化参数表，总读量为 18,600 B，即 2,325 个 R 拍。输出为 18,432 B，即 2,304 个 W 拍。相较于 Gemmini 的 31,456 B 读量，NPU 已减少 40.8698% 的外部读取。

由此可见，进一步减少需求缺失的空间很小。当前每周期 4 元素的内部返回能力，直接把 8 PE 的持续有效输入供应限制在峰值的一半。64 位外部 AXI 每拍可以携带 8 个 INT8；内部窗口响应每个元素已扩展为 16 位，现有 64 位响应只携带 4 个元素。

`vector_dma_wait=43228` 的定义包括 `win_busy` 和输出 DMA 活动，可以与计算重叠。它不能与 `vector_compute=20164` 相加，也不能全部解释成 PE 停止计算的周期。定义见 [vector_engine.sv](../rtl/npu/conv/vector_engine.sv) 第 543 至 550 行。

### 4.3 Gemmini DW 的计算映射

第三方分支的 DW 复用矩阵阵列，输入沿阵列行传播，部分和沿行反向累加。通道对应阵列行，卷积系数对应列；不同输出位置通过流水线交错处理。本例使用 8 个有效通道行，每个通道有 9 个非零 tap。其计算映射与 NPU 的 8 个乘法器逐 tap 处理方式不同。

实际 tile 为输出高度 6、输出宽度 24、通道数 8，共 16 次 DW launch，`execute_busy_cycles=10140`，完整任务为 34,438 周期。DW 的映射效率应结合通道、tap 和相位分析；256 MAC/cycle 仅描述完整矩阵阵列的名义峰值。

对应源码为固定 Gemmini 提交中的 [PE.scala](../../gemmini_dwconv_reference/src/main/scala/gemmini/PE.scala) 第 91 至 120 行、[Mesh.scala](../../gemmini_dwconv_reference/src/main/scala/gemmini/Mesh.scala) 第 51 至 65 行，以及 [ExecuteController.scala](../../gemmini_dwconv_reference/src/main/scala/gemmini/ExecuteController.scala) 第 614 至 636 行和第 1019 至 1040 行。DW 权重排布与软件 tile 调用见 [backend.cc](../verif/performance/cases/gemmini_comparison/model_runtime/backend.cc) 第 82 至 93 行、第 190 至 195 行。

## 5. Conv：内部展开带宽、IS 工作集与 PS 传播

### 5.1 四元素返回构成 36,864 周期的下界

本例有 1,024 个空间输出位置、16 个输入通道、16 个输出通道以及 9 个 kernel 位置：

\[
Q_{\mathrm{MAC}}=1,024\times16\times16\times9=2,359,296.
\]

矩阵阵列的理想计算下界是 `2359296 / 256 = 9216` 周期。窗口前端必须产生的展开输入元素数，包括补零元素，为：

\[
Q_{\mathrm{expanded}}=1,024\times16\times9=147,456.
\]

前端每周期最多输出 4 个元素，因此：

\[
T_{\mathrm{window,min}}=147,456/4=36,864\ \mathrm{cycles}.
\]

每个展开输入在本例参与 16 个输出通道的乘加，窗口供应最多支撑每周期 `4×16=64` 个 MAC，即阵列名义峰值的 25%。该供数下界已经比 Gemmini 原生卷积的 25,582 周期高 44.1013%。实际 NPU 为 57,409 周期，完整任务的阵列峰值利用率是 16.0532%。

外部真实输入读取次数不能代替这个内部展开数量。非补零展开元素为 `(3×32−2)²×16=141376`，对应 35,344 次四元素需求访问，与 `hits+misses=34171+1173` 相符；另有 6,080 个补零元素，由前端产生。

实例化在 [axi_dual_block_dma.sv](../rtl/npu/dma/axi_dual_block_dma.sv) 第 399 至 415 行明确使用 `.LANES(4)`。在 [conv_im2col_frontend.sv](../rtl/npu/conv/conv_im2col_frontend.sv) 第 223、224 行以及第 299 至 315 行中，普通输入和补零流均受到 `LANES` 限制；缓存返回的原始字宽为 32 位。

### 5.2 实测等待与当前 IS 复用

当前选择 IS，`ia_reuse=1, w_reuse=16`。交换后的输入供应关系见 [npu_top.sv](../rtl/npu/top/npu_top.sv) 第 984 至 991 行；第 1329 行让 IS 的图像窗口通过 kernel loader 进入驻留操作数存储。因此本例的 `weight_data_stall` 表示等待图像窗口形成下一个驻留块。

| 实测项 | 周期或次数 | 占完整周期比例 |
| --- | ---: | ---: |
| `weight_data_stall` | 25,438 周期 | 44.3101% |
| `weight_tail_stall` | 8,256 周期 | 14.3810% |
| `ia_data_stall` | 3,407 周期 | 5.9346% |
| `bias_stall` | 249 周期 | 0.4337% |
| `quant_stall`、`fifo_stall` | 均为 0 | 0% |
| `send_weight`、`send_ia` | 各 576 次 | 计数项 |
| `ia_row`、`store_weight` | 各 9,216 周期 | 各 16.0532% |

这些等待事件的条件见 [npu_controller.sv](../rtl/npu/control/npu_controller.sv) 第 388 至 410 行。`weight_data_stall` 只在部分和交接条件满足后统计，和同一状态中的 `weight_tail_stall` 互斥。整体窗口下界、这些状态计数及各 DMA busy 计数描述不同层次，不能全部相加。

本例共 `64 个空间微块×9 个K块=576` 次驻留块装载和计算启动。每次只有 16 个有效输入行，之后仍需让部分和沿 16 列传播。当前 PS 尾部计算见 [compute_core.sv](../rtl/npu/compute/compute_core.sv) 第 96 至 105 行；计算交接条件见第 237 至 245 行。实测 `dma_busy_kernel=54722`、`dma_busy_ia=1671`，也表明主要等待集中在窗口驻留操作数的供应。

PS 采用保留帧和替换帧。此配置的每帧长度为 `16+15=31` 个 16 元素向量，16 个保留帧加 1 个替换帧占用：

\[
31\times17\times16\times4=33,728\ \mathrm{B}.
\]

对应 256 个空间位置、16 个输出通道的有效累加值为 `256×16×4=16384 B`。差额来自传播帧的形状和替换空间。容量计算见 [host_schedule.py](../veri/top_regression/host_schedule.py) 第 180 至 205 行，存储结构见 [ps_buffer.sv](../rtl/npu/buffers/ps_buffer.sv) 第 26 至 31 行、第 51 至 66 行。这说明增加保留帧数量还需要考虑有效累加值的存放密度。

### 5.3 整个空间组及 halo 同时驻留的容量

IS 的一组包含 `16 个微块×16 个空间位置=256` 个位置，在宽度为 32 的图像中对应 8 个完整输出行。kernel loader 先遍历这一组空间微块，再前进到下一个 K 块，见 [kernel_loader_ctrl.sv](../rtl/npu/loaders/kernel_loader_ctrl.sv) 第 221 至 226 行、第 312 至 332 行。

这里的 halo 指计算空间组边缘输出所需的额外输入行或列。对于 `3×3` 卷积，如果把整个内部空间组及全部 halo 同时保留到该组所有 kernel 位置计算完成，需要容纳的原图区域为：

\[
(8+2)\times32\times16=5,120\ \mathrm{B}=5\ \mathrm{KiB}.
\]

图像最上方和最下方的组包含 9 个有效输入行，即 4,608 B。这些容量均超过 4,096 B 共享缓存，说明整组同时保留策略需要更大的空间。按 K 块和输入行的使用次序及时替换时，实际峰值活跃集合可以更小；需要结合该访问次序计算每行的保留期限。

W8 对应 4 个输出行，整个内部组及 halo 为 `(4+2)×32×16=3072 B=3 KiB`，可容纳在同一缓存中，并留下 1 KiB 容量用于预取等用途。它可以作为减少回访或组冲突风险的候选。该配置会增加权重读取次数，具体收益需要结合访问次序、缓存组映射和预取占用评估。

当前实测图像输入读取 24,672 B，唯一输入为 16,384 B，额外读取 8,288 B；需求命中率为 `34171 / 35344 = 96.681191%`。原始权重为 2,304 B，在 4 个空间组中共读取 9,216 B，加 64 B 偏置，恰有：

\[
24,672+4\times2,304+64=33,952\ \mathrm{B}.
\]

选择 W 时可以同时使用整组容量和逐行活跃集合两个约束。上述 8,288 B 是实测流量差值，其各次重复读取的成因需结合实际请求次序、行地址和替换事件分析。W8 的容量计算是候选调度的理论分析，本文未将它列为已测性能结果。

当前 windowed 缓存根据空间坐标、通道片段和输出行进度管理数据寿命，见 [conv_im2col_frontend.sv](../rtl/npu/conv/conv_im2col_frontend.sv) 第 320 至 351 行和 [conv_read_cache.sv](../rtl/npu/dma/cache/conv_read_cache.sv) 第 647 至 659 行。独立 next-use 几何预测器的组循环参数在 IS 中设为 0，见 [npu_top.sv](../rtl/npu/top/npu_top.sv) 第 1020 至 1023 行。将实际空间组和 K 块回访顺序加入缓存寿命计算，是提高此类访问顺序下复用效率的方向。

### 5.4 Gemmini 原生 Conv 如何供应阵列

Gemmini 的实际 tile 是输出高度 16、输出宽度 16、输出通道 16，通过四次 launch 覆盖整张输出。原始输入块保存在 scratchpad 中，执行阶段由输出位置与 kernel 位置生成输入地址，每次片上读取 16 个 INT8 通道；同一个 `16×16` 权重块跨该 tile 的 256 个空间输出位置复用。

本例 `execute_busy_cycles=9598`，与 9,216 周期的理想计算量相比，执行活动区间的逻辑计算效率为 `9216 / 9598 = 96.0200%`；以完整 25,582 周期计算，阵列峰值利用率为 36.0253%。两种比例分别包含执行活动区间和完整任务时间。

代码位置如下：

- [backend.cc](../verif/performance/cases/gemmini_comparison/model_runtime/backend.cc) 第 66 至 103 行：空间 tile 遍历和原生卷积调用。
- [LoopConv.scala](../../gemmini_dwconv_reference/src/main/scala/gemmini/LoopConv.scala) 第 268 至 282 行：原始输入的外部地址和 scratchpad 地址；第 634 至 661 行：滑窗输入地址与权重地址；第 761 至 786 行：先遍历空间位置，再更换 kernel 位置或输入通道块。
- [ExecuteController.scala](../../gemmini_dwconv_reference/src/main/scala/gemmini/ExecuteController.scala) 第 270 至 277 行、第 481 至 493 行：片上输入地址步进和 SRAM 读请求。

外部 AXI 也有差异：NPU 此例只观察到 1 个读请求在途，Gemmini 观察到 4 个。NPU 图像描述符的接受条件和完成处理仍包含前端及读通道排空，见 [axi_dual_block_dma.sv](../rtl/npu/dma/axi_dual_block_dma.sv) 第 248 至 260 行、第 312 至 318 行。缓存行填充由单个 `fill_state` 管理，见 [conv_read_cache.sv](../rtl/npu/dma/cache/conv_read_cache.sv) 第 637 至 645 行、第 683 至 697 行。这些条件限制了空间通路用多个请求隐藏首拍延迟的能力。

## 6. 架构改进方向与可计算下界

### 6.1 共享缓存原生返回 8 或 16 个元素

优先将共享 cache 的命中读取、窗口前端、响应队列以及消费者接口一起扩展。DW 以每周期 8 个通道元素为目标，普通 Conv 可选择每周期 16 个元素。这个输入吞吐目标可以采用以下两种内部格式：

| 内部格式 | 每拍 8 元素所需宽度 | 每拍 16 元素所需宽度 | 零点修正位置 |
| --- | ---: | ---: | --- |
| 已修正的 INT16 | 128 位 | 256 位 | 共享窗口前端 |
| 合法 INT8 请求的原始数据 | 64 位 | 128 位 | vec 或 loader 的并行输入级 |

原始 INT8 方案需要逐请求保留 dtype、zero-point、有效元素范围和响应目标信息。补零位置应返回输入 zero-point，经过相同修正后得到数值 0；输入级要使用足够宽的有符号运算保存修正结果。INT16 请求按其数据类型处理。

两种方案都需要缓存读端口、前端和队列达到相应的元素吞吐。通过重新组织现有 4 KiB 数据 RAM 的 bank 和同步读端口，可以保持数据容量并增加片上返回带宽，保留统一的 DMA 窗口缓存；外部 AXI 仍为 64 位。当前四元素限制来自每拍 64 位中携带四个已经修正的 INT16，以及前级 32 位原始缓存字的读取，两部分都需要纳入设计。以上格式选择均为待实现、待 RTL 验证的方案。

| 算例 | 当前返回宽度及下界 | 8 元素返回下界 | 16 元素返回下界 | 阵列或引擎计算下界 |
| --- | ---: | ---: | ---: | ---: |
| DW48，实际非补零元素 | 4 元素，40,328 周期 | 20,164 周期 | 返回部分 10,082 周期 | 8 PE 需要 20,164 周期 |
| Conv32，包含补零元素 | 4 元素，36,864 周期 | 18,432 周期 | 9,216 周期 | 256 PE 需要 9,216 周期 |

表中是返回服务和计算的理论下界，完整任务还包含填充、地址转换、PS、量化和写回。DW 使用 8 个 PE 时，16 元素响应需要输入队列吸收，计算吞吐仍受到 8 PE 限制。普通 Conv 加宽后，PS 传播和短计算块切换的重要性会增加。

### 6.2 让空间块大小、缓存寿命与 WS/IS 共同选择

调度应同时计算空间组及 halo 的整体容量、随访问次序变化的活跃集合、权重重复读取、PS 容量和每次计算持续长度。本例 W16 的内部组及 halo 为 5 KiB，W8 为 3 KiB；WS `R4W1` 则可以让一份驻留权重连续处理 64 个空间位置，将驻留权重装载次数从 576 降到 144，同时增加外部权重读取。

这些候选各有不同的服务需求。适合的缓存元数据可包含空间组、K 块、通道片段以及下一次使用或最后一次使用位置，从而按实际循环顺序保留后续仍需使用的数据。PS 也可以探索按有效输出坐标保存累加值的组织，以提高相同容量下的有效保留量。

### 6.3 重叠下一窗口填充、当前计算与先前输出

空间通路可以参考当前线性 DMA 的描述符上下文分离方式，分别保存待发请求和返回数据的目标信息，使下一组图像读取在当前组完成前发出。缓存行填充需要多个在途上下文，并维护同一行的请求合并、填充可见时刻及输出次序。

首拍期限仍按每个 AR 握手独立计时，SRAM 仍同步读取。收益来自提前发出请求、连续处理缓存命中，以及让 MAC、PS、量化和写回并行推进。上述方向均需要独立验证输出数值、边界和背压行为后再形成性能结果。

## 7. 调度代价应区分外部 AXI 与内部展开服务

当前 `host_schedule.py` 的空间配置使用 `lhs_bytes=2`，把窗口生成的 16 位元素作为操作数服务量估计。该算例选择 IS W16 时预测 `read_beats=38024`、`read_requests=9253`、`estimated_cycles=47277`；实测外部 AXI 为 4,244 个 R 拍、1,579 个 AR 请求，完整时间为 57,409 周期。

两个服务量应分别建模：

| 代价项 | 数据来源或计算方式 | 此 Conv 算例 |
| --- | --- | ---: |
| 外部 AXI 读取 | 实际缓存填充、重复读取、权重和参数 | 实测 33,952 B，4,244 拍 |
| 内部窗口返回 | 展开元素数及返回宽度 | 147,456 元素，当前至少 36,864 周期 |
| 阵列计算 | MAC 数及有效阵列形状 | 理想 9,216 周期 |
| 驻留块与 PS 调度 | 组数、每组有效行、传播尾部、可重叠交接 | 实测 576 次启动 |
| 输出服务 | 量化接受速率、写事务和 B 响应 | 实测 2,048 个 W 拍、1,024 个写请求 |

当前公式位于 [host_schedule.py](../veri/top_regression/host_schedule.py) 第 186 至 229 行。候选排序应先检查 IA、PS、输出存储和原图工作集的容量，再分别估计以上服务量及其依赖关系。对可以并行的部分使用吞吐约束，对必须先后完成的阶段计算串行开销；按缓存中的展开服务量推算外部 AXI 拍数会混合这两个不同的资源限制。

Dense 的实测说明，连续读响应能够把完整时间压到外部带宽下界附近。DW 和普通 Conv 的实测说明，共享缓存命中后的返回宽度、空间工作集和 PS 调度需要同时进入下一轮设计与驱动参数选择。
