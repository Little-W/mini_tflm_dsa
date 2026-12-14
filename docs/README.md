# 文档中心

本目录介绍 TFLM AI 领域专用加速器（DSA）的硬件结构、构建方法和验证入口。

- [快速开始](getting-started.md)：获取依赖、选择模型以及运行仿真的方法。
- [64 位 AXI 比较配置](axi64_configuration.md)：性能配置 PicoRV32 处理器、等容量数据 RAM、同步读取、可配置首拍延迟和多个在途请求参数。
- [64 位 AXI 算子比较](axi64_operators_sync8.md)：相同内存时序下的通用矩阵乘法、二维卷积与深度可分离卷积对比，以及全连接层逐项 1.2 倍性能检查。
- [64 位 AXI 完整模型比较](fair_axi64_models.md)：四个 TFLM 模型、第三方深度可分离卷积（Gemmini）与硬件图像转列（im2col）对比、逐层输出检查和 1000 倍周期预算。
- [64 位 AXI 瓶颈分析](axi64_bottlenecks.md)：全连接层外部带宽、深度可分离卷积窗口返回、二维卷积数据复用和部分和调度的实测结果与理论下界。
- [深度可分离卷积共享量化与性能比较](dw_shared_quant_20261121.md)：16 个深度可分离卷积处理单元、共享 16 通道量化、同步宽窗口读取，以及 64 位 AXI4 总线与 80 KiB 逻辑状态限制下的逐项比较。
- [Gemmini 对等测试与性能分析](gemmini_comparison.md)：三种 Gemmini 存储配置、34 个共同算子、四个完整模型、处理单元利用率、存储带宽与初始化开销。
- [硬件架构](architecture.md)：SoC 互连、统一计算路径、统一 64 KiB（8 个 8 KiB 存储体）三路动态分区共享 SRAM、F1-A 写回算子融合与 Plan C 硬件命令流取指架构。
- [NPU 模块组织与流水信号](rtl_module_layout.md)：RTL 目录划分、顶层与子模块职责对照、分层实例化结构、流水信号数组以及量化写回数据通路。
- [典型时序场景解析](timing_scenarios.md)：典型计算与搬运场景的周期级时序交互，涵盖硬件命令流取指、动态分区切换、写回残差融合与双通道 DMA 并发调度。
- [向量计算引擎](vector_engine.md)：深度可分离卷积、池化、逐元素加法与 Softmax 数据通路，输入复用、按配置共享的向最近偶数舍入量化流水线和结果写回机制。
- [算子融合优化](opt_operator_fusion.md)：F1-A 二维卷积与 8 位有符号逐元素加法（`Conv2D + ADD_S8`）写回融合通路、数据流复用与片上暂存区驻留机制。
- [VCE 源与目的地址重叠优化](opt_src_dst_overlap.md)：向量计算引擎源地址与目的地址重叠的安全放宽条件、边界校验规则与片上内存复用策略。
- [硬件命令流与离线编译器](opt_cmd_stream_compiler.md)：Plan C 硬件命令流取指器、时延感知的 NPUC v2 离线编译器、算子融合编排以及三个典型模型的打包流程。
- [VCE 完整模型测试结果](vce_model_performance.md)：32 位总线下的完整推理、逐算子周期、占比和正确性检查。
- [容量求解器](capacity.md)：统计缓冲数组与顺序逻辑状态，规划统一 64 KiB 共享 SRAM 在输入激活缓存、部分和缓存与片上暂存区之间的逐层动态存储体分区。
- [im2col 缓存容量配置](im2col_cache_configuration.md)：配置 512 字节至 64 KiB 输入缓存，查看对应二维卷积尺寸、状态开销与访存仿真结果。
- [共享输入激活与部分和缓存测量方法](shared_ia_ps_performance.md)：同一硬件和固件上的 32 位原始部分和与压缩部分和对照、逐层周期、完整网络周期与初始化成本。
- [软件与模型](software.md)：寄存器接口、底层驱动、Plan C 硬件命令流封装、TFLM 单自定义算子注册、离线编译器与 NMSIS 适配。
- [ASIC 综合与路径优化](asic_synthesis.md)：SMIC40 SRAM 宏单元、分阶段频率约束及前 100 条最大延时路径分析。
- [仿真监视模块](../verif/monitors/support/README.md)：测试平台性能统计、层级观察与 RTL 断言配置。
- [仿真与 FPGA](verification.md)：VCS 与 Verilator 回归测试套件、统一 64 KiB SRAM 与地址重叠验证、NPUC v2 端到端结果及 Vivado 综合流程。
- [FPGA 资源与时序规划](fpga_resource_budget.md)：150 MHz 约束下完整 SoC 的 LUT 分配，以及模块级优化与验证方法。
- [开源 FPGA 综合](open_fpga_synthesis.md)：使用 Yosys 工具链比较模块资源和组合逻辑级数。
- [FPGA 优化交接](fpga_optimization_handoff.md)：当前资源占用、验证方法和后续优化方向。
- [block_dma 统一矩阵与 im2col 接口](block_dma_im2col.md)：当前主设计，包含权重驻留模式与输入驻留模式的分块请求、返回接口、DMA 内部缓存、事务完成处理、驱动与验证程序。
- [NMSIS 与 SoC 卷积性能对照](conv_soc_performance.md)：真实 PicoRV32 处理器上比较原处理器图像转列加通用矩阵乘法与 DMA 硬件图像转列的周期、流量、参考程序和适用范围。
- [卷积源码交付与即时生成测试](conv_source_only.md)：使用固定提交 `148964d1`，测试向量、访问轨迹与编译产物在运行时生成，版本库仅保存源码。
- [硬件卷积集成与验证](hardware_conv.md)：运行时二维卷积配置、窗口数据复用、实际 RTL 与 NMSIS 协同仿真以及支持范围。
- [卷积专用缓存替换](conv_replacement.md)：可配置的未来访问预测策略、真实卷积神经网络比较与存储成本；当前窗口策略使用 4 KiB 共享数据缓存。

默认配置在统一 NPU 路径中启用 `PCR_ENGINE=1` 的帧存储模式，部分和采用固定 INT32 表示，硬件二维卷积与全连接算子共用同一组加载器、计算阵列与写回资源。在 `SIZE=16` 配置下，VCE 默认配置 16 个向量处理单元，并与矩阵路径共享 DMA 与窗口缓存；在矩阵量化提供完整 16 条计算通道时，深度可分离卷积共用该量化流水线。窗口缓存的数据容量由 `IM2COL_CACHE_BYTES` 控制，默认配置为 4 KiB，采用 128 字节缓存行与双路组相联结构，其同步读取宽度独立于外部总线宽度。片上共享存储统一采用 64 KiB（8 个 8 KiB 存储体）三路动态分区 SRAM，支持在每条任务中将 8 个物理存储体动态划分为输入激活缓存、部分和缓存与片上暂存区，并配合 F1-A 写回融合通路（二维卷积与 8 位有符号逐元素加法融合）与安全的 VCE 源、目的地址重叠机制减少片外访存。控制面采用 Plan C 硬件命令流架构，由离线 NPUC v2 编译器提前生成包含内存分区与融合调度的紧凑命令流，经由 TFLM 单自定义算子提交至硬件命令流取指器顺序执行，从而消除逐层返回主机处理器调度所产生的控制开销。AXI4 数据宽度通过 `NPU_AXI_DATA_WIDTH` 选择 32 位或 64 位，AXI-Lite 配置接口保持 32 位数据与 16 位地址。

寄存器的完整定义见 [寄存器说明](../drivers/registers_v2.md)，FPGA 工程参数见 [Vivado 工程说明](../fpga/vivado/tflm_ai_dsa_soc/README.md)。
