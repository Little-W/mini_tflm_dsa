# NPU 模块组织与流水信号

## 模块层次总览

NPU 硬件设计按控制面、片上存储、计算引擎、输出写回与总线搬运五个层次组织，顶层由 `npu_axil_top` 封装寄存器接口、硬件命令流取指器、片上暂存区路由器与计算顶层 `npu_top`。

![NPU 硬件模块层次与数据通路对应关系](figures/module_hierarchy_overview.png)

## 文件组织

设计源文件按功能域划分目录，部分紧密耦合的小型辅助模块已合并至所属子系统文件中以减少跨文件接口开销。下表列出主要 RTL 源文件的真实路径、职责分工与物理行数（含端口声明、注释与空行），并在各子系统下标注对应的微架构数据流图、时序图与实例图。

### 顶层封装与 AXI 控制面

- 对应插图：[统一 64 KiB NPU 架构图](figures/unified_64k_npu_arch.png)、[命令流取指状态机与全链路反压数据流图](figures/cmd_fetcher_backpressure_flow.png)、[命令流取指与动态 SRAM 重分区时序图](figures/timing_cmd_fetcher_repartition.png)、[NPUC v2 离线编译与命令流重定位流程图](figures/npuc_v2_compiler_flow.png)。

| 文件 | 职责 | 行数 |
| --- | --- | ---: |
| `rtl/axi_top/npu_axil_top.sv` | 连接 AXI-Lite 配置接口、命令流取指器、片上暂存区路由器与 NPU 计算顶层，提供时钟门控与中断输出 | 967 |
| `rtl/axi_top/npu_axil_reg_if.sv` | 实现 AXI-Lite 寄存器读写、任务配置锁存、硬件能力上报、执行状态反馈与中断控制 | 1,331 |
| `rtl/axi_top/npu_cmd_fetcher.sv` | 硬件命令流取指器，通过 AXI4 突发读从共享内存拉取 64 位寄存器配置命令并写入内部寄存器端口 | 271 |
| `rtl/axi_top/npu_local_sram_router.sv` | 片上统一暂存区 AXI4 地址拦截与 64 位/128 位总线桥接，命中局部地址段时直连共享 SRAM 端口，其余地址直通外部总线 | 435 |

### 计算顶层与矩阵路径

- 对应插图：[NPU 硬件模块层次总图](figures/module_hierarchy_overview.png)、[16×16 DiP 脉动阵列与矩阵引擎微架构数据流图](figures/systolic_array_dip_dataflow.png)。

| 文件 | 职责 | 行数 |
| --- | --- | ---: |
| `rtl/npu/top/npu_top.sv` | 任务接收与中止状态机、矩阵与向量子系统选择、统一共享存储例化、DMA 仲裁互连与完成握手 | 1,973 |
| `rtl/npu/top/npu_task_configuration.sv` | 任务配置流水、分块容量计算、输出分组边界与资源预留 | 1,020 |
| `rtl/npu/top/npu_matrix_engine.sv` | 帧级调度、输入/权重/偏置操作数加载控制与脉动阵列计算驱动 | 1,621 |
| `rtl/npu/top/npu_output_pipeline.sv` | 封装结果环形桥接、主动拉取重量化、窄流打包、写回残差融合与统一输出写回 | 573 |
| `rtl/npu/top/npu_operand_cache_bridge.sv` | 操作数读取缓存的任务范围约束与访问接口桥接 | 195 |
| `rtl/npu/control/ps_window_scheduler.sv` | 帧命令调度、部分和存储预留与位置预测流水 | 964 |

### 写回、量化与算子融合

- 对应插图：[重量化流水线与矩阵/向量双引擎交互微架构数据流图](figures/requant_matrix_vce_interaction.png)、[F1-A Conv2D 与 ADD_S8 写回融合数据通路图](figures/f1a_conv_add_fusion.png)、[F1-A 写回流水融合时序图](figures/timing_f1a_fusion_pipeline.png)。

| 文件 | 职责 | 行数 |
| --- | --- | ---: |
| `rtl/npu/writeback/bridge/ps_result_ring_bridge.sv` | 共享部分和 SRAM 统一结果池、并发水位线控制、输入驻留模式转置读取与深度可分离卷积双槽直通队列 | 747 |
| `rtl/npu/writeback/requant/vec_requant.sv` | 主动窄拉取重量化引擎，按计算通道并行度从结果桥接流水取数，统一服务矩阵计算、深度可分离卷积与向量标量/加法复用 | 1,244 |
| `rtl/npu/writeback/packer/requant_to_oa_packer.sv` | 无块随机存储器单拍打包器，将窄通道量化结果组装为对齐总线宽度的直连数据拍 | 321 |
| `rtl/npu/writeback/fusion/npu_fusion_add.sv` | 写回流式残差融合单元（`Conv2D + ADD_S8`），预取残差分支并分时复用重量化加法通路，未使能时零周期旁路 | 452 |
| `rtl/npu/writeback/writer/oa_writer.sv` | 统一输出激活写回控制器，按二维行列布局生成带字节掩码的 DMA 写回命令，同时支持矩阵与向量引擎写回 | 786 |

### 片上共享存储与缓冲

- 对应插图：[统一 64 KiB SRAM 8-Bank 交叉开关与三路并发微架构图](figures/unified_sram_bank_crossbar_detail.png)、[动态三路分区与安全地址重叠机制图](figures/src_dst_overlap_sram.png)、[片上存储路由仲裁与 Zero-WAR 地址重叠时序图](figures/timing_sram_router_overlap.png)。

| 文件 | 职责 | 行数 |
| --- | --- | ---: |
| `rtl/npu/buffers/ia_ps_channel_ram.sv` | 三路动态分区统一片上 SRAM（输入激活、四通道条带化部分和与跨层暂存区），配置期完成物理存储体互斥划分 | 706 |
| `rtl/npu/buffers/ia_ps_shared_ram.sv` | 输入激活与部分和共享片上存储阵列，提供两端口输入激活与四端口部分和的动态分体仲裁与低深度读返回复用 | 687 |
| `rtl/npu/buffers/vector_shared_store.sv` | 向量引擎独占任务期间的共享存储适配器，复用输入激活区存放权重并复用四通道部分和端口存放 INT32 结果行 | 251 |
| `rtl/npu/buffers/partial_sum/ps_buffer_wide_fifo.sv` | 部分和宽位宽先入先出队列、帧长度记录与同步回放控制 | 256 |

### 卷积展开前端与向量计算子系统

- 对应插图：[Im2Col 微架构数据流与 Conv2D / ConvDW 逐步展开流程图](figures/im2col_dataflow_and_examples.png)、[标准 3×3 Conv2D 方格展开实例图](figures/im2col_conv2d_grid_walkthrough.png)、[16-PE VCE 向量计算引擎微架构与多算子数据流图](figures/vce_16pe_dataflow_detail.png)、[VCE 算子族总览与硬件数据通路复用架构图](figures/vce_operator_matrix_and_modes.png)。

| 文件 | 职责 | 行数 |
| --- | --- | ---: |
| `rtl/npu/conv/im2col/conv_im2col_frontend.sv` | 硬件图像转列前端顶层，协调几何步长、窗口描述符准备、输出数据流与预取控制 | 1,653 |
| `rtl/npu/conv/conv_im2col_frontend_pkg.sv` | 图像转列前端状态类型与公共结构体定义 | 32 |
| `rtl/npu/conv/vector/vector_subsystem.sv` | 向量计算子系统顶层，整合向量引擎、16 位偏置加载器、16 位深度可分离卷积后端与 8 位加法突发写回 | 1,835 |
| `rtl/npu/conv/vector/vector_engine.sv` | 向量算术数据通路、规约运算单元、结果槽位管理与写回组装 | 1,920 |
| `rtl/npu/conv/vector/vector_control.sv` | 向量任务配置与范围检查、循环位置推进、计算阶段状态机与错误排空控制 | 2,011 |
| `rtl/npu/conv/vector/vector_address.sv` | 空间坐标边界、窗口读取请求资格、DMA 地址生成与区间合法性校验 | 1,316 |
| `rtl/npu/conv/vector/vector_operand_store.sv` | 向量输入窗口、权重、量化参数及累加结果的片上缓冲与存储体映射 | 1,328 |
| `rtl/npu/conv/vector_engine_control_pkg.sv` | 向量控制状态类型与状态资格辅助函数 | 55 |

### DMA 搬运与窗口缓存

- 对应插图：[双路块 DMA、Im2Col 地址生成与 AXI4 读保护微架构数据流图](figures/dma_im2col_read_guard_detail.png)、[Window Cache 微架构数据流与 3×3 滑动窗口复用实例流程图](figures/window_cache_dataflow_and_walkthrough.png)、[3×3 滑动窗口缓存槽位方格推演图](figures/window_cache_grid_walkthrough.png)。

| 文件 | 职责 | 行数 |
| --- | --- | ---: |
| `rtl/npu/dma/block/axi_block_dma_arbiter.sv` | AXI 块搬运前端仲裁器，仲裁输入激活、权重、偏置、量化参数与向量读取请求，并与输出写回通道并行共享 DMA | 786 |
| `rtl/npu/dma/block/axi_dual_block_dma.sv` | 统一矩阵块读取与硬件图像转列双模式 DMA，集成窗口请求队列、读写地址范围保护、跨页拆分与独立写回通道 | 790 |
| `rtl/npu/dma/block/axi_linear_block_dma.sv` | 线性二维块搬运引擎与 AXI 写突发 4 KiB 页边界拆分保护单元，负责在途事务跟踪与元素解包 | 1,513 |
| `rtl/npu/dma/cache/conv_windowed_cache.sv` | 卷积窗口组相联数据缓存，负责命中查询、替换策略、缺失回填与保序响应 | 665 |

每个子模块拥有明确的状态和运算职责。模块接口使用具名连接，新增接口的输入、输出及实例边界信号分别使用 `i_`、`o_` 和实例名称前缀。组合与时序逻辑采用 `assign`、`always_comb` 和 `always_ff`，接口明确描述位宽、符号和数组维度。

## 子系统插图导航

下表汇总各硬件子系统对应的微架构数据流图、周期时序图与方格实例推演图，便于对照 RTL 源码快速定位数据通路与控制交互关系。

| 硬件子系统 | 微架构数据流图 | 时序图 / 方格实例图 | 解读文档 |
| --- | --- | --- | --- |
| 顶层封装与 AXI 控制面 | [unified_64k_npu_arch.png](figures/unified_64k_npu_arch.png)、[cmd_fetcher_backpressure_flow.png](figures/cmd_fetcher_backpressure_flow.png)、[npuc_v2_compiler_flow.png](figures/npuc_v2_compiler_flow.png) | [timing_cmd_fetcher_repartition.png](figures/timing_cmd_fetcher_repartition.png) | [硬件架构](architecture.md)、[硬件命令流与离线编译器](opt_cmd_stream_compiler.md) |
| 计算顶层与矩阵路径 | [module_hierarchy_overview.png](figures/module_hierarchy_overview.png)、[systolic_array_dip_dataflow.png](figures/systolic_array_dip_dataflow.png) | — | [硬件架构](architecture.md)、[NPU 模块组织与流水信号](rtl_module_layout.md) |
| 写回、量化与算子融合 | [requant_matrix_vce_interaction.png](figures/requant_matrix_vce_interaction.png)、[f1a_conv_add_fusion.png](figures/f1a_conv_add_fusion.png) | [timing_f1a_fusion_pipeline.png](figures/timing_f1a_fusion_pipeline.png) | [统一量化运算](unified_requant.md)、[算子融合优化](opt_operator_fusion.md) |
| 片上共享存储与缓冲 | [unified_sram_bank_crossbar_detail.png](figures/unified_sram_bank_crossbar_detail.png)、[src_dst_overlap_sram.png](figures/src_dst_overlap_sram.png) | [timing_sram_router_overlap.png](figures/timing_sram_router_overlap.png) | [共享片上存储映射](shared_ram_mapping.md)、[VCE 源与目的地址重叠优化](opt_src_dst_overlap.md) |
| 卷积展开前端（Im2Col） | [im2col_dataflow_and_examples.png](figures/im2col_dataflow_and_examples.png) | [im2col_conv2d_grid_walkthrough.png](figures/im2col_conv2d_grid_walkthrough.png) | [block_dma 统一矩阵与 im2col 接口](block_dma_im2col.md)、[im2col 前端说明](im2col_frontend.md) |
| 向量计算子系统（16-PE VCE） | [vce_16pe_dataflow_detail.png](figures/vce_16pe_dataflow_detail.png)、[vce_operator_matrix_and_modes.png](figures/vce_operator_matrix_and_modes.png) | [dw_pool_architecture.png](figures/dw_pool_architecture.png) | [向量计算引擎](vector_engine.md) |
| DMA 搬运与窗口缓存 | [dma_im2col_read_guard_detail.png](figures/dma_im2col_read_guard_detail.png)、[window_cache_dataflow_and_walkthrough.png](figures/window_cache_dataflow_and_walkthrough.png) | [window_cache_grid_walkthrough.png](figures/window_cache_grid_walkthrough.png) | [block_dma 统一矩阵与 im2col 接口](block_dma_im2col.md)、[调度与窗口缓存](scheduling_and_window_cache.md) |

## 分层结构

顶层保存任务边界及共享接口，子模块分别拥有配置、运行状态、存储接口和数据运算，辅助模块实现独立比较、加法、选择与格式转换。

| 上层模块 | 主要子模块 | 职责划分 |
| --- | --- | --- |
| `npu_axil_top` | `npu_axil_reg_if`、`npu_cmd_fetcher`、`npu_local_sram_router`、`npu_top` | 寄存器接口、命令流取指、片上暂存区路由与计算顶层封装 |
| `npu_top` | `npu_matrix_engine`、`npu_output_pipeline`、`vector_subsystem`、`axi_block_dma_arbiter`、`ia_ps_channel_ram`（或 `ia_ps_shared_ram`）、`vector_shared_store` | 矩阵计算、输出写回、向量子系统、共享 DMA 仲裁与统一片上存储 |
| `npu_matrix_engine` | `npu_task_configuration`、`ps_window_scheduler`、`compute_core`、`ia_loader`、`kernel_loader`、`bias_loader` | 任务配置、帧调度、脉动阵列计算与操作数加载 |
| `npu_output_pipeline` | `ps_result_ring_bridge`、`vec_requant`、`requant_to_oa_packer`、`npu_fusion_add`、`oa_writer` | 结果环形池、主动窄拉取量化、单拍打包、残差融合与统一写回 |
| `axi_block_dma_arbiter` | `axi_dual_block_dma`（含 `axi_linear_block_dma`、`axi_write_page_guard`、`conv_im2col_frontend`、`conv_window_queue`） | 读客户端仲裁、线性与图像展开双模搬运及写通道页边界保护 |
| `vector_subsystem` | `vector_engine`、`s16_bias_loader`、`s16_dw_backend`、`vector_add_s8_burst` | 向量计算执行、16 位偏置与深度卷积后端及 8 位加法突发写回 |
| `vector_engine` | `vector_engine_control`、`vector_engine_address`、`vector_engine_operand_store`、`vector_reduce_alu` | 状态机控制、地址生成、操作数存储与规约算术 |
| `conv_im2col_frontend` | `conv_im2col_control`、`conv_im2col_descriptor_stages`、`conv_im2col_request`、`conv_im2col_stream_groups`、`conv_windowed_cache` | 状态控制、描述符分阶段准备、缓存请求索引、通道分组与窗口缓存 |

模块头说明职责和状态行为，端口声明逐项附有中文功能注释。数组下标及 packed 字段的含义在定义或连接处说明。普通算术表达式和存储数组由综合器推断实现资源。`use_dsp`、`ram_style` 等推断属性用于描述综合选择；除 FPGA 顶层时钟门控 `BUFGCE` 条件编译分支外，计算与存储源文件不直接实例化底层原语。

## 请求与状态计算

`conv_im2col_request_index` 将十个描述符来源的像素位置和输入行坐标组成 packed 数组，共用描述符内部选择。随后与下一输出行、下一卷积核位置和当前像素三个来源一起完成请求选择。完整窗口索引保持共享移位计算。

`conv_descriptor_position` 在分块接收边沿保存后续位置。`conv_descriptor_group_context` 随通道和配置的原有更新事件保存三位高段范围关系，低段比较继续使用当前输入列数。寄存派生值减少重复组合计算，输入接收、输出有效及完成事件沿用原有拍序。

`conv_cache_lookup_valid_select` 为队首请求、普通输入、需求缺失和预览请求分别完成有效位读取与同周期写入转发，再按来源选择结果。缓存容量、替换状态、返回队列和请求接收规则由上层缓存模块维护。

## 流水信号数组

同一字段在连续阶段中的保存值使用一个数组，数组下标表示阶段。阶段控制向量、数据数组与批次编号共同推进；每个元素的更新使能和复位条件由其所在阶段决定。横纵坐标使用按轴索引的数组，具体含义见表中说明。

| 所属模块 | 数组示例 | 含义 |
| --- | --- | --- |
| `conv_im2col_request_index` | `incoming_candidate`（十项）、`request_candidate`（四项） | 描述符候选及四个请求来源中的像素与行坐标 |
| `conv_im2col_runtime_registers` | `o_input_coordinate`、`o_row_coordinate`（各两项）、`o_descriptor_index`（三项） | 当前坐标、输出行起点，以及分块起始位置、归约位置和卷积核位置 |
| `conv_descriptor_group_context` | `compare_channel`、`compare_group`、`compare_flags`（各四项） | 当前状态、新配置、解码结果和保存窗口的高段比较 |
| `requant_compute_lane` | `amount_q`（`p_amount_stages` 项）、`valid_q`、`lane_enable_q` | 移位参数、有效状态和尾部通道掩码 |
| `vec_requant` | `batch_pipe_q` | 分时计算批次编号 |
| `npu_task_configuration` | `cfg_mode_q[0:2]`、`cfg_k_q[0:2]`、`cfg_m_q[0:2]`、`o_cfg_n_q[0:2]` | 三个配置阶段中的模式和矩阵尺寸 |
| `npu_matrix_engine` | `base_q`（三项）、`offset_q`、`packed_q`、`wide_q`（各两项） | 权重预取各阶段的地址与格式 |
| `ps_window_scheduler` | `prediction_depth_q`、`prediction_column_q`（各三项） | 三个预测阶段的深度位置和列位置 |
| `ps_window_scheduler` | `prediction_reads_frame_q`（两项） | 请求接收、帧选择两个阶段的元数据读取条件 |
| `vector_engine` | `q_right`（三项）、`q_index`（七项） | 本地量化的移位参数和输出元素编号 |
| `conv_im2col_prefetch` | `channel_q`（两项）、`reference_q`、`reference_retire_q` | 两个阶段的预取通道、参考请求字段及参考缓存释放计数 |
| `conv_im2col_prefetch` | `accepted_coordinate_q`、`projected_coordinate_q`、`output_coordinate_q`（各两项） | 各上下文的横纵坐标，下标 0、1 分别表示横轴、纵轴 |

算术中间结果的位宽或数值含义不同时分别声明，例如有符号乘积、移位后的商和舍入结果，便于检查截断位置、符号扩展和进位处理。

## 量化与写回流水线

矩阵累加结果先经 `npu_output_pipeline.u_ps_result_ring_bridge` 写入共享部分和 SRAM 顶部环形区，再由 `vec_requant` 按 `REQUANT_COMPUTE_LANES = 4`（128 位对齐四路 32 位元素）主动发起窄拉取进入 `requant_compute_lane`。逐张量参数广播至各通道，逐通道参数按元素索引读取，INT8 与 INT16 由模式输入选择。

单通道量化流水线包含七个使能边沿：乘法三个阶段、移位两个阶段、舍入与偏移一个阶段、裁剪与输出一个阶段。量化输出经 `requant_to_oa_packer` 组装为对齐总线宽度的单拍数据流；若启用 F1-A 写回残差融合，`npu_fusion_add` 通过空闲读 DMA 通道预取残差分支并分时复用 `vec_requant` 的四路加法通路完成 `Conv2D + ADD_S8` 融合，否则以零周期组合路径直通至 `oa_writer`。

向量引擎执行深度可分离卷积时，通过独立双槽直通队列旁路共享部分和 SRAM 端口争用，并直接复用 `vec_requant` 的参数缓存与窄拉取量化通道；向量标量旁路与并行 `ADD_S8`/`ADD_S16` 同样复用 `vec_requant` 的算术资源。详细接口和数值语义见 [统一量化运算](unified_requant.md)。

## 构建与检查

ASIC、Verilator、Makefile 和 Vivado 入口使用完整子模块清单，package 位于消费者之前。`scripts/rtl/source_files.py` 为局部测试解析工程内的模块依赖。

```bash
python3 verif/shared/cases/rtl_layout/check.py --out build/rtl_layout
python3 verif/shared/cases/rtl_layout/check_prepared_tile_width.py --out build/prepared_tile_width
python3 verif/fpga/cases/fpga_integration/run.py --out build/fpga_integration --verilator verilator --jobs 1
python3 verif/asic/integration/run.py --out build/asic_integration --verilator verilator --jobs 1
```

文件组织检查覆盖模块与文件名称、重复定义、资源选择标志、原语使用规范与生产入口依赖，并单独记录资源推断属性。
