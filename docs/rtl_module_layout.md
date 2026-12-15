# NPU 模块组织与流水信号

## 模块层次总览

硬件设计按顶层系统集成、AXI 封装控制面、片上共享存储、矩阵与向量计算引擎、输出量化写回以及总线块搬运六个功能域组织。NPU 顶层由 `rtl/axi_top/npu_axil_top.sv` 封装寄存器接口 `npu_axil_reg_if`、64 深度预取命令流提取器 `npu_cmd_fetcher`、片上共享暂存区（Scratchpad）路由器 `npu_local_sram_router`、折叠在顶层文件中的 16 位空间状态捕获单元 `s16_status_capture` 以及计算顶层 `npu_top`。

![NPU 硬件模块层次与数据通路对应关系](figures/module_hierarchy_overview.png)

## 扁平化 RTL 目录布局

`rtl/` 目录已完成扁平化归并，所有子目录最大深度不超过 3 层，各子系统的包定义文件（`*_pkg.sv`）与对应模块共置同一目录，紧密耦合的小型辅助模块（例如 `s16_status_capture` 与 `dma_register_buffer`）按功能归并至所属主文件中。当前仓库共计 119 个 `.sv`/`.v` 源文件、54,788 行代码，顶层目录结构如下：

```text
rtl/
├── soc_top.sv                 # SoC 顶层集成（1,263 行）
├── axi_top/                   # AXI-Lite 封装、命令流提取器与 0xF000_0000 本地路由（5 个文件）
├── common/                    # 通用算术、比较、逻辑与寄存器堆基础单元（23 个文件）
│   ├── arithmetic/            # 加法器、移位与舍入单元（8 个文件）
│   ├── compare/               # 无符号与有符号比较器（9 个文件）
│   ├── logic/                 # 多路选择与编码逻辑（5 个文件）
│   └── memory/                # 通用寄存器堆 regfile.v（1 个文件）
├── soc/                       # SoC 处理器、互连、总线缓冲、存储器与外设（14 个文件）
│   ├── bus_buffers/           # 双槽乒乓通道缓冲与 AXI/AXI-Lite 封装（2 个文件）
│   ├── cpu/                   # PicoRV32 处理器与协处理器接口 pcpi/（7 个文件）
│   ├── interconnect/          # SoC AXI4 交叉开关矩阵 soc_axi_interconnect.sv（1 个文件）
│   ├── memory/                # 片上 AXI4 主存储器与启动存储（2 个文件）
│   └── peripherals/           # AXI-Lite 通用异步收发器外设（2 个文件）
└── npu/                       # NPU 计算主体与子系统（76 个文件）
    ├── top/                   # NPU 顶层、任务配置、矩阵引擎、输出流水线与缓存桥（6 个文件）
    ├── control/               # 矩阵主控制器与部分和窗口调度器（2 个文件）
    ├── compute/               # 16×16 DiP 脉动阵列、处理单元与计算流水封装（3 个文件）
    ├── vector/                # 16-PE 向量子系统、引擎、控制、地址与 16 位空间通路（10 个文件）
    ├── conv/                  # 卷积展开前端 im2col/ 与专用读通道 axi_read/（17 个文件）
    ├── dma/                   # 块搬运引擎 block/、窗口缓存 cache/ 与操作数读缓存（10 个文件）
    ├── loaders/               # 偏置 bias/、输入激活 ia/ 与权重 kernel/ 加载器（9 个文件）
    ├── buffers/               # 统一共享片上 SRAM、向量共享存储与部分和队列（5 个文件）
    ├── ps_compact/            # 部分和帧存储与地址辅助单元（2 个文件）
    ├── writeback/             # 结果环形桥、主动拉取重量化 requant/、融合与写回（10 个文件）
    └── zo/                    # 零阶优化片上伪随机扰动发生器与控制单元（2 个文件）
```

## 源文件职责与代码规模

下表按功能域列出主要 RTL 源文件的真实路径、职责分工与物理行数（含端口声明、注释与空行，取自当前源码统计），并在各子系统下标注对应的微架构数据流图、时序图与实例图。

### 顶层封装与 AXI 控制面

- 对应插图：[统一 64 KiB NPU 架构图](figures/unified_64k_npu_arch.png)、[AXI 顶层封装模块层次与通道互连图](rtl_manual/figures/axi_top/hierarchy-ports.png)、[硬件命令流提取器 64 深度预取架构图](figures/cmd_fetcher_64deep_fifo.png)、[0xF000_0000 本地 SRAM 路由与快速通路架构图](figures/local_sram_fastpath_router.png)、[命令流提取器批量预取时序图](rtl_manual/figures/axi_top/cmd-fetcher-prefetch.png)、[本地 SRAM 快速通路仲裁时序图](rtl_manual/figures/axi_top/local-sram-fastpath.png)。

| 文件 | 职责 | 行数 |
| --- | --- | ---: |
| `rtl/soc_top.sv` | SoC 顶层集成 PicoRV32 处理器、AXI4 互连矩阵、乒乓缓冲、NPU、主存储器与通用异步收发器 | 1,263 |
| `rtl/axi_top/npu_axil_top.sv` | 连接寄存器接口、命令流提取器、片上暂存区路由器、折叠式 `s16_status_capture` 与计算主体 `npu_top`，提供 `BUFGCE` 时钟门控与中断输出 | 971 |
| `rtl/axi_top/npu_axil_reg_if.sv` | 实现 AXI-Lite 32 位寄存器读写、64×32 位 FPGA 分布式影子读回、三级复位触发器划分、硬件能力上报与中断控制 | 1,339 |
| `rtl/axi_top/npu_cmd_fetcher.sv` | 64 位硬件命令流提取器，内置 64 深度分布式 RAM 预取 FIFO 与六状态机，支持批量突发预取与零气泡层间发射 | 343 |
| `rtl/axi_top/npu_local_sram_router.sv` | 片上统一暂存区 `0xF000_0000` 地址拦截、8 深度读写保序队列与 64 位/128 位总线宽窄桥接 | 475 |
| `rtl/axi_top/axil_top_with_ram.sv` | 面向独立仿真与验证的顶层封装，将 `npu_axil_top` 与片上行为主存储器 `soc_axi_ram` 直接互连 | 271 |

### 计算顶层与矩阵路径

- 对应插图：[NPU 硬件模块层次总图](figures/module_hierarchy_overview.png)、[16×16 DiP 脉动阵列与矩阵引擎微架构数据流图](figures/systolic_array_dip_dataflow.png)。

| 文件 | 职责 | 行数 |
| --- | --- | ---: |
| `rtl/npu/top/npu_top.sv` | 任务接收与中止状态机、矩阵与向量子系统选择、统一共享存储例化、卷积前端 128 位快速通路仲裁与完成握手 | 2,015 |
| `rtl/npu/top/npu_task_configuration.sv` | 任务配置流水、分块容量计算、输出分组边界与资源预留 | 1,001 |
| `rtl/npu/top/npu_matrix_engine.sv` | 帧级调度、输入/权重/偏置操作数加载控制与脉动阵列计算驱动 | 1,625 |
| `rtl/npu/top/npu_output_pipeline.sv` | 封装结果环形桥接、主动拉取重量化、窄流打包、写回残差融合与统一输出写回 | 573 |
| `rtl/npu/top/npu_operand_cache_bridge.sv` | 操作数读取缓存的任务范围约束与访问接口桥接 | 199 |
| `rtl/npu/top/frame_address_prepare.sv` | 帧级输出与部分和地址基址预计算单元 | 266 |
| `rtl/npu/control/npu_controller.sv` | 矩阵计算任务主控制状态机与阶段切换控制 | 298 |
| `rtl/npu/control/ps_window_scheduler.sv` | 帧命令调度、部分和存储预留与位置预测流水 | 1,031 |

### 写回、量化与算子融合

- 对应插图：[重量化流水线与矩阵/向量双引擎交互微架构数据流图](figures/requant_matrix_vce_interaction.png)、[F1-A Conv2D 与 ADD_S8 写回融合数据通路图](figures/f1a_conv_add_fusion.png)、[F1-A 写回流水融合时序图](figures/timing_f1a_fusion_pipeline.png)。

| 文件 | 职责 | 行数 |
| --- | --- | ---: |
| `rtl/npu/writeback/ps_result_ring_bridge.sv` | 共享部分和 SRAM 统一结果池、并发水位线控制、输入驻留模式转置读取与深度可分离卷积双槽直通队列 | 822 |
| `rtl/npu/writeback/requant/vec_requant.sv` | 主动窄拉取重量化引擎，按计算通道并行度从结果桥接流水取数，统一服务矩阵计算、深度可分离卷积与向量标量/加法复用 | 1,296 |
| `rtl/npu/writeback/requant_to_oa_packer.sv` | 无块随机存取存储器单拍打包器，将窄通道量化结果组装为对齐总线宽度的直连数据拍 | 321 |
| `rtl/npu/writeback/npu_fusion_add.sv` | 写回流式残差融合单元（`Conv2D + ADD_S8`），预取残差分支并分时复用重量化加法通路，未使能时零周期旁路 | 452 |
| `rtl/npu/writeback/oa_writer.sv` | 统一输出激活写回控制器，按二维行列布局生成带字节掩码的 DMA 写回命令，同时支持矩阵与向量引擎写回 | 786 |

### 片上共享存储与部分和帧存储

- 对应插图：[统一 64 KiB SRAM 8-Bank 交叉开关与三路并发微架构图](figures/unified_sram_bank_crossbar_detail.png)、[动态三路分区与安全地址重叠机制图](figures/src_dst_overlap_sram.png)、[片上存储路由仲裁与 Zero-WAR 地址重叠时序图](figures/timing_sram_router_overlap.png)。

| 文件 | 职责 | 行数 |
| --- | --- | ---: |
| `rtl/npu/buffers/ia_ps_channel_ram.sv` | 三路动态分区统一片上 SRAM（输入激活、四通道条带化部分和与跨层暂存区），配置期完成物理存储体互斥划分 | 849 |
| `rtl/npu/buffers/ia_ps_shared_ram.sv` | 输入激活与部分和共享片上存储阵列，提供两端口输入激活与四端口部分和的动态分体仲裁与低深度读返回复用 | 699 |
| `rtl/npu/buffers/vector_shared_store.sv` | 向量引擎独占任务期间的共享存储适配器，复用输入激活区存放权重并复用四通道部分和端口存放 INT32 结果行 | 251 |
| `rtl/npu/buffers/ps_buffer.sv` | 脉动阵列底部部分和按行接收缓冲 | 237 |
| `rtl/npu/buffers/ps_buffer_wide_fifo.sv` | 部分和宽位宽先入先出队列、帧长度记录与同步回放控制 | 256 |
| `rtl/npu/ps_compact/ps_frame_store.sv` | 多 K 分块部分和帧存储控制器、16 项帧槽目录与 4 通道回放解码队列 | 728 |

### 卷积展开前端与向量计算子系统

- 对应插图：[Im2Col 微架构数据流与 Conv2D / ConvDW 逐步展开流程图](figures/im2col_dataflow_and_examples.png)、[标准 3×3 Conv2D 方格展开实例图](figures/im2col_conv2d_grid_walkthrough.png)、[16-PE VCE 向量计算引擎微架构与多算子数据流图](figures/vce_16pe_dataflow_detail.png)、[VCE 算子族总览与硬件数据通路复用架构图](figures/vce_operator_matrix_and_modes.png)。

| 文件 | 职责 | 行数 |
| --- | --- | ---: |
| `rtl/npu/conv/im2col/conv_im2col_frontend.sv` | 硬件图像转列前端顶层，协调几何步长、窗口描述符准备、本地 SRAM 128 位直读判断、输出数据流与预取控制 | 2,953 |
| `rtl/npu/vector/vector_subsystem.sv` | 向量计算子系统顶层，整合向量引擎、16 位偏置加载器、16 位深度可分离卷积后端与 8 位加法突发写回 | 1,834 |
| `rtl/npu/vector/vector_engine.sv` | 向量算术数据通路、规约运算单元、结果槽位管理与写回组装 | 2,114 |
| `rtl/npu/vector/vector_control.sv` | 向量任务配置与范围检查、循环位置推进、计算阶段状态机与错误排空控制 | 2,196 |
| `rtl/npu/vector/vector_address.sv` | 空间坐标边界、窗口读取请求资格、DMA 地址生成与区间合法性校验 | 1,322 |
| `rtl/npu/vector/vector_operand_store.sv` | 向量输入窗口、权重、量化参数及累加结果的片上缓冲与存储体映射 | 1,341 |
| `rtl/npu/vector/s16_dw_datapath.sv` | 16 位深度可分离卷积乘加与通道流水数据通路 | 730 |
| `rtl/npu/vector/s16_spatial_pool.sv` | 16 位空间平均池化、最大池化与最小池化数据通路 | 732 |
| `rtl/npu/vector/vector_engine_control_pkg.sv` | 向量控制状态类型与状态资格辅助函数 | 55 |

### DMA 搬运、总线缓冲与窗口缓存

- 对应插图：[双路块 DMA、Im2Col 地址生成与 AXI4 读保护微架构数据流图](figures/dma_im2col_read_guard_detail.png)、[环形双槽写寄存器缓冲与下游反压扇出隔离结构图](rtl_manual/figures/soc/dma_ring_write_buffer.png)、[Window Cache 微架构数据流与 3×3 滑动窗口复用实例流程图](figures/window_cache_dataflow_and_walkthrough.png)、[3×3 滑动窗口缓存槽位方格推演图](figures/window_cache_grid_walkthrough.png)。

| 文件 | 职责 | 行数 |
| --- | --- | ---: |
| `rtl/npu/dma/block/axi_block_dma_arbiter.sv` | AXI4 块搬运前端仲裁器，仲裁输入激活、权重、偏置、量化参数与向量读取请求，透传卷积前端 128 位本地 SRAM 快速通路并与写回通道并行共享 DMA | 800 |
| `rtl/npu/dma/block/axi_dual_block_dma.sv` | 统一矩阵块读取与硬件图像转列双模式 DMA，并在文件首部集成环形 2 槽写寄存器缓冲 `dma_register_buffer` 以隔离 `m_axi_wready` 高扇出 | 820 |
| `rtl/npu/dma/block/axi_linear_block_dma.sv` | 线性二维块搬运引擎、64 位分级字节左旋对齐网络 `g_write_rot_64b` 与 AXI4 写突发 4 KiB 页边界拆分保护单元 `axi_write_page_guard` | 1,553 |
| `rtl/npu/dma/cache/conv_windowed_cache.sv` | 卷积窗口组相联数据缓存，负责命中查询、替换策略、缺失回填与保序响应 | 665 |
| `rtl/soc/bus_buffers/soc_axi_pingpong_chan.sv` | SoC 通用双槽乒乓通道 FIFO，用于切断 AXI4 与 AXI-Lite 通道组合路径 | 126 |
| `rtl/soc/bus_buffers/soc_axi_pingpong_wrappers.sv` | SoC 完整 AXI4、只读、只写与 AXI-Lite 乒乓缓冲封装 | 501 |

每个子模块拥有明确的状态和运算职责。模块接口使用具名连接，新增接口的输入、输出及实例边界信号分别使用 `i_`、`o_` 和实例名称前缀。组合与时序逻辑采用 `assign`、`always_comb` 和 `always_ff`，接口明确描述位宽、符号和数组维度。

## 子系统插图导航

下表汇总各硬件子系统对应的微架构数据流图、周期时序图与方格实例推演图，便于对照 RTL 源码快速定位数据通路与控制交互关系。

| 硬件子系统 | 微架构数据流图 | 时序图 / 方格实例图 | 解读文档 |
| --- | --- | --- | --- |
| 顶层封装与 AXI 控制面 | [unified_64k_npu_arch.png](figures/unified_64k_npu_arch.png)、[hierarchy-ports.png](rtl_manual/figures/axi_top/hierarchy-ports.png)、[cmd_fetcher_64deep_fifo.png](figures/cmd_fetcher_64deep_fifo.png)、[local_sram_fastpath_router.png](figures/local_sram_fastpath_router.png) | [cmd-fetcher-prefetch.png](rtl_manual/figures/axi_top/cmd-fetcher-prefetch.png)、[local-sram-fastpath.png](rtl_manual/figures/axi_top/local-sram-fastpath.png) | [硬件架构](architecture.md)、[AXI 接口与本地存储封装](rtl_manual/axi_top.md)、[硬件命令流与离线编译器](opt_cmd_stream_compiler.md) |
| 计算顶层与矩阵路径 | [module_hierarchy_overview.png](figures/module_hierarchy_overview.png)、[systolic_array_dip_dataflow.png](figures/systolic_array_dip_dataflow.png) | — | [硬件架构](architecture.md)、[NPU 模块组织与流水信号](rtl_module_layout.md) |
| 写回、量化与算子融合 | [requant_matrix_vce_interaction.png](figures/requant_matrix_vce_interaction.png)、[f1a_conv_add_fusion.png](figures/f1a_conv_add_fusion.png) | [timing_f1a_fusion_pipeline.png](figures/timing_f1a_fusion_pipeline.png) | [统一量化运算](unified_requant.md)、[算子融合优化](opt_operator_fusion.md) |
| 片上共享存储与缓冲 | [unified_sram_bank_crossbar_detail.png](figures/unified_sram_bank_crossbar_detail.png)、[src_dst_overlap_sram.png](figures/src_dst_overlap_sram.png) | [timing_sram_router_overlap.png](figures/timing_sram_router_overlap.png) | [共享片上存储映射](shared_ram_mapping.md)、[VCE 源与目的地址重叠优化](opt_src_dst_overlap.md) |
| 卷积展开前端（Im2Col） | [im2col_dataflow_and_examples.png](figures/im2col_dataflow_and_examples.png) | [im2col_conv2d_grid_walkthrough.png](figures/im2col_conv2d_grid_walkthrough.png) | [block_dma 统一矩阵与 im2col 接口](block_dma_im2col.md)、[im2col 前端说明](im2col_frontend.md) |
| 向量计算子系统（16-PE VCE） | [vce_16pe_dataflow_detail.png](figures/vce_16pe_dataflow_detail.png)、[vce_operator_matrix_and_modes.png](figures/vce_operator_matrix_and_modes.png) | [dw_pool_architecture.png](figures/dw_pool_architecture.png) | [向量计算引擎](vector_engine.md) |
| DMA 搬运、总线缓冲与窗口缓存 | [dma_im2col_read_guard_detail.png](figures/dma_im2col_read_guard_detail.png)、[dma_ring_write_buffer.png](rtl_manual/figures/soc/dma_ring_write_buffer.png)、[window_cache_dataflow_and_walkthrough.png](figures/window_cache_dataflow_and_walkthrough.png) | [window_cache_grid_walkthrough.png](figures/window_cache_grid_walkthrough.png) | [block_dma 统一矩阵与 im2col 接口](block_dma_im2col.md)、[通道缓冲](rtl_manual/soc/bus_buffers.md)、[调度与窗口缓存](scheduling_and_window_cache.md) |

## 分层结构

顶层保存任务边界及共享接口，子模块分别拥有配置、运行状态、存储接口和数据运算，辅助模块实现独立比较、加法、选择与格式转换。

| 上层模块 | 主要子模块 | 职责划分 |
| --- | --- | --- |
| `npu_axil_top` | `npu_axil_reg_if`、`npu_cmd_fetcher`、`npu_local_sram_router`、`s16_status_capture`（同文件折叠）、`npu_top` | 寄存器接口、64 深度预取命令流提取、片上共享暂存区路由、16 位状态捕获与计算顶层封装 |
| `npu_top` | `npu_matrix_engine`、`npu_output_pipeline`、`vector_subsystem`、`axi_block_dma_arbiter`、`ia_ps_channel_ram`（或 `ia_ps_shared_ram`）、`vector_shared_store` | 矩阵计算、输出写回、向量子系统、共享 DMA 仲裁、128 位本地 SRAM 快速通路与统一片上存储 |
| `npu_matrix_engine` | `npu_task_configuration`、`ps_window_scheduler`、`compute_core`、`ia_loader`、`kernel_loader`、`bias_loader` | 任务配置、帧调度、脉动阵列计算与操作数加载 |
| `npu_output_pipeline` | `ps_result_ring_bridge`、`vec_requant`、`requant_to_oa_packer`、`npu_fusion_add`、`oa_writer` | 结果环形池、主动窄拉取量化、单拍打包、残差融合与统一写回 |
| `axi_block_dma_arbiter` | `axi_dual_block_dma`（含 `dma_register_buffer`、`axi_linear_block_dma`、`axi_write_page_guard`、`conv_im2col_frontend`、`conv_window_queue`） | 读客户端仲裁、线性与图像展开双模搬运、环形 2 槽写缓冲及写通道页边界保护 |
| `vector_subsystem` | `vector_engine`、`s16_bias_loader`、`s16_dw_backend`、`vector_add_s8_burst` | 向量计算执行、16 位偏置与深度卷积后端及 8 位加法突发写回 |
| `vector_engine` | `vector_engine_control`、`vector_engine_address`、`vector_engine_operand_store`、`vector_reduce_alu` | 状态机控制、地址生成、操作数存储与规约算术 |
| `conv_im2col_frontend` | `conv_im2col_control`、`conv_im2col_descriptor_stages`、`conv_im2col_request`、`conv_im2col_stream_groups`、`conv_windowed_cache` | 状态控制、描述符分阶段准备、缓存请求索引、通道分组与窗口缓存 |

模块头说明职责和状态行为，端口声明逐项附有中文功能注释。数组下标及 packed 字段的含义在定义或连接处说明。普通算术表达式和存储数组由综合器依据访问语义（同步读或异步读）自然推断为块随机存取存储器、分布式 LUTRAM 或寄存器阵列，不依赖强制综合存储属性约束；除 FPGA 顶层时钟门控 `BUFGCE` 条件编译分支外，计算与存储源文件不直接实例化底层原语。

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

文件组织检查覆盖模块与文件名称、重复定义、目录深度上限、原语使用规范与生产入口依赖，并核对全部子模块与顶层打包清单的一致性。
