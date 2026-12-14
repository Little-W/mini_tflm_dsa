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
- [共享片上存储映射](shared_ram_mapping.md)：统一 64 KiB 共享 SRAM 的三路动态存储体映射、交叉开关仲裁与地址重叠边界规则。
- [统一量化运算](unified_requant.md)：四路窄拉取重量化流水线接口、向最近偶数舍入定点数值语义，以及矩阵与向量引擎共享量化机制。
- [向量计算引擎](vector_engine.md)：深度可分离卷积、池化、逐元素加法与 Softmax 数据通路，输入复用、按配置共享的向最近偶数舍入量化流水线和结果写回机制。
- [算子融合优化](opt_operator_fusion.md)：F1-A 二维卷积与 8 位有符号逐元素加法（`Conv2D + ADD_S8`）写回融合通路、数据流复用与片上暂存区驻留机制。
- [VCE 源与目的地址重叠优化](opt_src_dst_overlap.md)：向量计算引擎源地址与目的地址重叠的安全放宽条件、边界校验规则与片上内存复用策略。
- [硬件命令流与离线编译器](opt_cmd_stream_compiler.md)：Plan C 硬件命令流取指器、时延感知的 NPUC v2 离线编译器、算子融合编排以及三个典型模型的打包流程。
- [VCE 完整模型测试结果](vce_model_performance.md)：32 位总线下的完整推理、逐算子周期、占比和正确性检查。
- [容量求解器](capacity.md)：统计缓冲数组与顺序逻辑状态，规划统一 64 KiB 共享 SRAM 在输入激活缓存、部分和缓存与片上暂存区之间的逐层动态存储体分区。
- [im2col 缓存容量配置](im2col_cache_configuration.md)：配置 512 字节至 64 KiB 输入缓存，查看对应二维卷积尺寸、状态开销与访存仿真结果。
- [im2col 前端说明](im2col_frontend.md)：硬件图像转列前端三级流水线、坐标步进状态机、跨 Tap 复用与边界补零旁路结构。
- [调度与窗口缓存](scheduling_and_window_cache.md)：帧级部分和调度、双路组相联窗口缓存替换策略与端到端反压机制。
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

## 全库插图导航索引

本仓库 `docs/figures/` 目录收录架构总览、微架构数据流、周期级时序、方格实例推演与性能实测五类插图。所有 `.drawio` 源文件均可通过 `python3 docs/figures/render_drawio.py <file.drawio>` 重新渲染为高分辨率 PNG 并执行文字边界检查。

### 架构总览与编译流程插图

| 插图文件（PNG / 源文件） | 主题内容 | 对应硬件子系统 | 对应 RTL / 脚本文件 | 解读文档 |
| --- | --- | --- | --- | --- |
| [unified_64k_npu_arch.png](figures/unified_64k_npu_arch.png) / [drawio](figures/unified_64k_npu_arch.drawio) | 异构 SoC 与统一 64 KiB 片上存储 NPU 硬件架构 | SoC 互连与 NPU 顶层封装 | `rtl/axi_top/npu_axil_top.sv`、`rtl/npu/top/npu_top.sv` | [硬件架构](architecture.md) |
| [module_hierarchy_overview.png](figures/module_hierarchy_overview.png) / [drawio](figures/module_hierarchy_overview.drawio) | NPU 完整硬件模块层次总图 | 全芯片五层模块组织 | `rtl/axi_top/npu_axil_top.sv`、`rtl/npu/top/npu_top.sv` | [NPU 模块组织与流水信号](rtl_module_layout.md) |
| [npuc_v2_compiler_flow.png](figures/npuc_v2_compiler_flow.png) / [drawio](figures/npuc_v2_compiler_flow.drawio) | NPUC v2 离线编译器与命令流合并重定位流程 | 离线编译器与 Plan C 命令流 | `scripts/models/npuc_compiler.py`、`rtl/axi_top/npu_cmd_fetcher.sv` | [硬件命令流与离线编译器](opt_cmd_stream_compiler.md)、[软件与模型](software.md) |

### 微架构数据流与子系统交互插图

| 插图文件（PNG / 源文件） | 主题内容 | 对应硬件子系统 | 对应 RTL 文件 | 解读文档 |
| --- | --- | --- | --- | --- |
| [cmd_fetcher_backpressure_flow.png](figures/cmd_fetcher_backpressure_flow.png) / [drawio](figures/cmd_fetcher_backpressure_flow.drawio) | 命令流取指状态机、AXI4 总线归属切换与全链路反压数据流 | 控制面命令流取指与 AXI4 仲裁 | `rtl/axi_top/npu_cmd_fetcher.sv`、`rtl/axi_top/npu_axil_reg_if.sv` | [硬件命令流与离线编译器](opt_cmd_stream_compiler.md)、[典型时序场景解析](timing_scenarios.md) |
| [unified_sram_bank_crossbar_detail.png](figures/unified_sram_bank_crossbar_detail.png) / [drawio](figures/unified_sram_bank_crossbar_detail.drawio) | 统一 64 KiB SRAM 8-Bank 交叉开关、动态分区与三路并发微架构 | 片上统一 64 KiB 共享存储 | `rtl/npu/buffers/ia_ps_channel_ram.sv`、`rtl/npu/buffers/ia_ps_shared_ram.sv`、`rtl/axi_top/npu_local_sram_router.sv` | [共享片上存储映射](shared_ram_mapping.md)、[容量求解器](capacity.md) |
| [src_dst_overlap_sram.png](figures/src_dst_overlap_sram.png) / [drawio](figures/src_dst_overlap_sram.drawio) | 统一 64 KiB 片上 SRAM 动态三路分区与安全地址重叠机制 | 共享存储分区与反向安全地址重叠 | `rtl/npu/buffers/ia_ps_channel_ram.sv`、`rtl/npu/conv/vector/vector_control.sv` | [VCE 源与目的地址重叠优化](opt_src_dst_overlap.md)、[共享片上存储映射](shared_ram_mapping.md) |
| [systolic_array_dip_dataflow.png](figures/systolic_array_dip_dataflow.png) / [drawio](figures/systolic_array_dip_dataflow.drawio) | 16×16 DiP 脉动阵列与矩阵引擎微架构数据流 | 矩阵计算子系统与脉动阵列 | `rtl/npu/top/npu_matrix_engine.sv`、`rtl/npu/control/ps_window_scheduler.sv` | [硬件架构](architecture.md)、[NPU 模块组织与流水信号](rtl_module_layout.md) |
| [requant_matrix_vce_interaction.png](figures/requant_matrix_vce_interaction.png) / [drawio](figures/requant_matrix_vce_interaction.drawio) | 重量化流水线（`vec_requant`）与矩阵 / 向量双引擎交互及反压数据流 | 统一重量化与输出写回流水线 | `rtl/npu/top/npu_output_pipeline.sv`、`rtl/npu/writeback/bridge/ps_result_ring_bridge.sv`、`rtl/npu/writeback/requant/vec_requant.sv`、`rtl/npu/writeback/writer/oa_writer.sv` | [统一量化运算](unified_requant.md)、[向量计算引擎](vector_engine.md) |
| [f1a_conv_add_fusion.png](figures/f1a_conv_add_fusion.png) / [drawio](figures/f1a_conv_add_fusion.drawio) | F1-A 算子融合（`Conv2D + ADD_S8`）写回流水数据通路与访存对比 | F1-A 写回流式残差融合 | `rtl/npu/writeback/fusion/npu_fusion_add.sv`、`rtl/npu/top/npu_output_pipeline.sv` | [算子融合优化](opt_operator_fusion.md) |
| [dma_im2col_read_guard_detail.png](figures/dma_im2col_read_guard_detail.png) / [drawio](figures/dma_im2col_read_guard_detail.drawio) | 双路块 DMA、Im2Col 地址生成与 AXI4 读保护微架构数据流 | 双路块 DMA、读保护与片上路由 | `rtl/npu/dma/block/axi_block_dma_arbiter.sv`、`rtl/npu/dma/block/axi_dual_block_dma.sv`、`rtl/npu/dma/block/axi_linear_block_dma.sv`、`rtl/axi_top/npu_local_sram_router.sv` | [block_dma 统一矩阵与 im2col 接口](block_dma_im2col.md) |
| [im2col_dataflow_and_examples.png](figures/im2col_dataflow_and_examples.png) / [drawio](figures/im2col_dataflow_and_examples.drawio) | Im2Col 前端三级流水线数据流与 Conv2D / ConvDW 逐步展开流程 | 硬件图像转列（Im2Col）前端 | `rtl/npu/conv/im2col/conv_im2col_frontend.sv`、`rtl/npu/conv/conv_im2col_frontend_pkg.sv` | [block_dma 统一矩阵与 im2col 接口](block_dma_im2col.md)、[im2col 前端说明](im2col_frontend.md) |
| [window_cache_dataflow_and_walkthrough.png](figures/window_cache_dataflow_and_walkthrough.png) / [drawio](figures/window_cache_dataflow_and_walkthrough.drawio) | Window Cache 微架构数据流与 3×3 滑动窗口复用实例流程 | 卷积窗口组相联缓存与保序队列 | `rtl/npu/dma/cache/conv_windowed_cache.sv`、`rtl/npu/top/npu_operand_cache_bridge.sv` | [block_dma 统一矩阵与 im2col 接口](block_dma_im2col.md)、[调度与窗口缓存](scheduling_and_window_cache.md) |
| [vce_16pe_dataflow_detail.png](figures/vce_16pe_dataflow_detail.png) / [drawio](figures/vce_16pe_dataflow_detail.drawio) | 16-PE VCE 向量计算引擎微架构、单 PE 多模式通路与反压链路 | 16-PE 向量计算引擎 | `rtl/npu/conv/vector/vector_subsystem.sv`、`rtl/npu/conv/vector/vector_engine.sv`、`rtl/npu/conv/vector/vector_control.sv`、`rtl/npu/conv/vector/vector_operand_store.sv`、`rtl/npu/buffers/vector_shared_store.sv` | [向量计算引擎](vector_engine.md) |
| [vce_operator_matrix_and_modes.png](figures/vce_operator_matrix_and_modes.png) / [drawio](figures/vce_operator_matrix_and_modes.drawio) | VCE 算子族总览、Opcode 译码与三大硬件执行通路复用架构 | VCE 算子族译码与通路复用 | `rtl/npu/conv/vector/vector_control.sv`、`rtl/npu/conv/vector/vector_address.sv`、`rtl/npu/conv/vector/vector_subsystem.sv` | [向量计算引擎](vector_engine.md) |

### 周期级时序插图

| 插图文件（PNG / 源文件） | 主题内容 | 对应硬件子系统 | 对应 RTL 文件 | 解读文档 |
| --- | --- | --- | --- | --- |
| [timing_cmd_fetcher_repartition.png](figures/timing_cmd_fetcher_repartition.png) / [drawio](figures/timing_cmd_fetcher_repartition.drawio) | 硬件命令流执行与动态 SRAM 重分区周期时序 | 命令流取指与共享 SRAM 重分区 | `rtl/axi_top/npu_cmd_fetcher.sv`、`rtl/npu/buffers/ia_ps_channel_ram.sv` | [典型时序场景解析](timing_scenarios.md) |
| [timing_f1a_fusion_pipeline.png](figures/timing_f1a_fusion_pipeline.png) / [drawio](figures/timing_f1a_fusion_pipeline.drawio) | F1-A 写回流水融合时序（逐拍重叠与残差预取握手） | F1-A 写回残差融合与 DMA 读并发 | `rtl/npu/writeback/fusion/npu_fusion_add.sv`、`rtl/npu/writeback/requant/vec_requant.sv`、`rtl/npu/writeback/writer/oa_writer.sv` | [典型时序场景解析](timing_scenarios.md)、[算子融合优化](opt_operator_fusion.md) |
| [timing_sram_router_overlap.png](figures/timing_sram_router_overlap.png) / [drawio](figures/timing_sram_router_overlap.drawio) | 统一 64 KiB SRAM 三路路由仲裁与 Zero-WAR 安全地址重叠时序 | 片上 SRAM 路由仲裁与地址重叠 | `rtl/axi_top/npu_local_sram_router.sv`、`rtl/npu/buffers/ia_ps_channel_ram.sv`、`rtl/npu/conv/vector/vector_control.sv` | [典型时序场景解析](timing_scenarios.md)、[共享片上存储映射](shared_ram_mapping.md) |

### 方格实例推演插图

| 插图文件（PNG / 源文件） | 主题内容 | 对应硬件子系统 | 对应 RTL 文件 | 解读文档 |
| --- | --- | --- | --- | --- |
| [im2col_conv2d_grid_walkthrough.png](figures/im2col_conv2d_grid_walkthrough.png) / [drawio](figures/im2col_conv2d_grid_walkthrough.drawio) | 标准 3×3 Conv2D 特征图方格展开、边界补零与 16 通道 K-Tile 步进推演 | 硬件图像转列（Im2Col）前端 | `rtl/npu/conv/im2col/conv_im2col_frontend.sv` | [block_dma 统一矩阵与 im2col 接口](block_dma_im2col.md)、[im2col 前端说明](im2col_frontend.md) |
| [window_cache_grid_walkthrough.png](figures/window_cache_grid_walkthrough.png) / [drawio](figures/window_cache_grid_walkthrough.drawio) | 3×3 滑动窗口 2-Way PLRU 缓存槽位命中、超前预取与换行回收方格推演 | 卷积窗口组相联缓存 | `rtl/npu/dma/cache/conv_windowed_cache.sv` | [block_dma 统一矩阵与 im2col 接口](block_dma_im2col.md)、[调度与窗口缓存](scheduling_and_window_cache.md) |

### 性能对比与设计空间图表

| 插图文件（PNG / 矢量源） | 主题内容 | 对应硬件子系统 | 对应 RTL / 绘图脚本 | 解读文档 |
| --- | --- | --- | --- | --- |
| [dw_pool_architecture.png](figures/dw_pool_architecture.png) / [svg](figures/dw_pool_architecture.svg) | 深度可分离卷积与池化共享执行结构示意图 | VCE 深度卷积与池化数据通路 | `rtl/npu/conv/vector/vector_engine.sv`、`docs/figures/render_dw_pool.py` | [向量计算引擎](vector_engine.md) |
| [dw_pool_pe_comparison.png](figures/dw_pool_pe_comparison.png) / [svg](figures/dw_pool_pe_comparison.svg) | 不同 PE 并行度下深度可分离卷积与池化周期对比 | VCE 并行度设计空间 | `rtl/npu/conv/vector/vector_subsystem.sv`、`docs/figures/render_dw_pool.py` | [深度可分离卷积共享量化与性能比较](dw_shared_quant_20261121.md) |
| [dw_shared_quant_20261121.png](figures/dw_shared_quant_20261121.png) / [svg](figures/dw_shared_quant_20261121.svg) | 共享 16 通道量化下深度可分离卷积逐项加速比 | 共享重量化流水线 | `rtl/npu/writeback/requant/vec_requant.sv`、`docs/figures/render_dw_shared_quant.py` | [深度可分离卷积共享量化与性能比较](dw_shared_quant_20261121.md) |
| [gemmini_comparison.png](figures/gemmini_comparison.png) / [svg](figures/gemmini_comparison.svg) | Gemmini 三种存储配置与本设计在共同算子及完整模型上的实测对比 | 端到端 NPU 系统性能 | `rtl/npu/top/npu_top.sv`、`docs/figures/render_gemmini_comparison.py` | [Gemmini 对等测试与性能分析](gemmini_comparison.md) |

## 默认配置概览

默认配置在统一 NPU 路径中启用 `PCR_ENGINE=1` 的帧存储模式，部分和采用固定 INT32 表示，硬件二维卷积与全连接算子共用同一组加载器、计算阵列与写回资源。在 `SIZE=16` 配置下，VCE 默认配置 16 个向量处理单元，并与矩阵路径共享 DMA 与窗口缓存；在矩阵量化提供完整 16 条计算通道时，深度可分离卷积共用该量化流水线。窗口缓存的数据容量由 `IM2COL_CACHE_BYTES` 控制，默认配置为 4 KiB，采用 128 字节缓存行与双路组相联结构，其同步读取宽度独立于外部总线宽度。片上共享存储统一采用 64 KiB（8 个 8 KiB 存储体）三路动态分区 SRAM，支持在每条任务中将 8 个物理存储体动态划分为输入激活缓存、部分和缓存与片上暂存区，并配合 F1-A 写回融合通路（二维卷积与 8 位有符号逐元素加法融合）与安全的 VCE 源、目的地址重叠机制减少片外访存。控制面采用 Plan C 硬件命令流架构，由离线 NPUC v2 编译器提前生成包含内存分区与融合调度的紧凑命令流，经由 TFLM 单自定义算子提交至硬件命令流取指器顺序执行，从而消除逐层返回主机处理器调度所产生的控制开销。AXI4 数据宽度通过 `NPU_AXI_DATA_WIDTH` 选择 32 位或 64 位，AXI-Lite 配置接口保持 32 位数据与 16 位地址。

寄存器的完整定义见 [寄存器说明](../drivers/registers_v2.md)，FPGA 工程参数见 [Vivado 工程说明](../fpga/vivado/tflm_ai_dsa_soc/README.md)。
