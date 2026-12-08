# RTL 设计手册总索引

本手册介绍 `soc_top` 系统、软件配置接口和各功能模块。本文中的寄存器偏移均为字节偏移；参数默认值与构建配置分别列示，实际实例可以覆盖这些值。

## 常用名称

| 名称 | 本文中的含义 |
| --- | --- |
| RTL | 描述寄存器、运算和控制过程的硬件设计代码。 |
| SoC | 把处理器、计算模块、存储器和外部接口集成在一起的系统。 |
| CPU、NPU | CPU 运行软件和配置任务；NPU 执行神经网络中的矩阵、卷积和向量计算。 |
| AXI、AXI-Lite | 芯片内部的数据访问总线。AXI 用于成批搬运数据，AXI-Lite 用于读写控制寄存器。 |
| DMA | 根据给定地址和长度自动搬运数据的硬件模块。 |
| IA、OA、PS | 分别表示计算输入、计算输出和部分和。部分和是尚未完成全部累加的中间结果。 |
| PE | 阵列中的一个计算单元，主要完成乘法和加法。 |
| WS、IS | 两种数据处理方式。WS 在阵列中保存权重并传递输入；IS 在阵列中保存输入并传递权重。 |
| SRAM、Bank | SRAM 是芯片内的静态存储器；一个 Bank 是其中可以独立控制访问的存储块，也称为存储体。 |
| INT8、INT16 | 分别表示 8 位和 16 位有符号整数。 |
| 位、字节、KiB | 一个字节包含 8 位；1 KiB 等于 1024 字节。 |
| NHWC | 数据依次按批次、图像行、图像列和通道排列。 |
| `tap` | 卷积核中的一个空间位置，例如一个 `3×3` 卷积核包含九个这样的位置。 |

接口中的 `valid` 表示发送内容有效，`ready` 表示接收端可以接收。两者在同一个时钟上升沿均为 1 时，完成一次传输。下文将“一个时钟周期”和“一次数据传输”分别描述；接收端暂停时，一次传输需要等待后续时钟周期。

## 系统架构

`soc_top` 集成 PicoRV32、NPU、共享 AXI RAM、UART 和系统控制寄存器。处理器的原生存储接口通过 `pico_native_to_axi` 转换为 AXI，NPU 通过 AXI 主接口搬运数据；互连将处理器访问分配给 RAM、NPU AXI-Lite、UART 和系统控制接口。NPU 与 UART 的 AXI-Lite 接口前各有缓冲，处理器、NPU 和 RAM 的 AXI 缓冲由顶层参数选择。`npu_busy` 同时连接互连的 `npu_bus_lock`。`npu_irq` 同时连接 PicoRV32 的 `irq[3]` 和 SoC 顶层输出；CPU 复位后中断处于屏蔽状态，由软件配置中断入口并解除相应屏蔽。

当 `npu_busy=1` 时，互连暂停向所有目标发出新的 CPU 读地址和写地址，包括 RAM、NPU 寄存器、UART、系统控制，以及未分配给任何目标的地址。已经进入读地址队列的请求也要等待解锁后发出；已经开始的 CPU 写事务可以继续传送写数据。处理器在此期间发起的状态轮询会等待，直到 NPU 完成并解除总线锁定。

![SoC 系统架构](figures/system/soc_architecture.png)

[系统架构图可编辑源文件](figures/system/soc_architecture.drawio)

![NPU 总体架构](figures/system/npu_architecture.png)

[NPU 架构图可编辑源文件](figures/system/npu_architecture.drawio)

[图中功能名称与 RTL 模块的对应关系](figures/system/npu_architecture_mapping.md)。矩阵、向量及共享存储的模块组织见 [NPU 功能域索引](npu.md)。

[NPU 共享存储连接图](figures/system/shared-storage-ports.png)展示矩阵与向量任务对共享 RAM 的访问；[可编辑图源](figures/system/shared-storage-ports.drawio)提供对应的 Draw.io 文件。

### 关键模块的运作原理

[卷积展开与窗口缓存的设计解读](design/README.md)从完整任务出发，介绍滑窗坐标、数据复用和各处理阶段的重叠，再逐步连接到下列模块说明。

[缓存、im2col 与计算单元的连接及信号](design/conv-input-connections.md)逐项说明分块请求、缓存请求、输入存储读写、输出等待与完成条件。

| 主题 | 详细示意与说明 |
| --- | --- |
| 脉动阵列 | [PE 行列、激活斜向传播、权重与部分和连接](compute/ws_systolic_array.md)，[单个 PE 的寄存器与乘加数据通路](compute/ws_systolic_cell.md)。 |
| im2col | [输入图像、卷积滑窗与展开矩阵](conv/conv_im2col_frontend.md)，[坐标遍历与字节地址生成](conv/conv_im2col_geometry.md)。 |
| 窗口缓存 | [请求、查询、替换选择与 AXI 填充数据流](dma-cache/windowed-dataflow.md)。 |

### 顶层控制与复杂时序

[时序用例索引](timing/README.md)集中说明顶层寄存器控制、前端请求接替、窗口队列以及范围读取。各例列出初始条件、关键上升沿、时序图及对应的仿真入口。

[完整长周期场景](timing/long-scenarios.md)进一步展示冷缓存填充、多通道连续返回、错误排空与恢复，以及 1326 周期的 NPU 真实计算、量化、写回和完成过程。

### 顶层接口

| 信号 | 方向 | 作用 |
| --- | --- | --- |
| `clk` | 输入 | 系统工作时钟。 |
| `rst_n` | 输入 | 低电平有效的系统复位。 |
| `mem_reload_req` | 输入 | RAM 初始化数据重载请求；当前 `soc_axi_ram` 未使用此输入。 |
| `npu_busy` | 输出 | NPU 任务执行状态。 |
| `npu_irq` | 输出 | NPU 中断请求。 |
| `uart_tx` | 输出 | UART 串行发送数据。 |
| `uart_rx` | 输入 | UART 串行接收数据。 |
| `soc_finish` | 输出 | 程序完成状态。 |
| `soc_status[31:0]` | 输出 | 软件状态码。 |
| `cpu_trap` | 输出 | 处理器异常停止指示 |

`rst_n` 为低电平时，CPU 桥和 UART 内核在 `clk` 上升沿同步复位，复位期间需要提供时钟。

### 默认地址空间

以下为 `soc_top` 默认参数下的 CPU 地址译码。RAM 大小为 `CPU_MEM_DP × 4` 字节，默认 `CPU_MEM_DP=524288`。

| 目标 | 地址范围 | 说明 |
| --- | --- | --- |
| 共享 RAM | `0x0000_0000–0x001F_FFFF` | CPU 和 NPU 使用的存储器 |
| UART | `0x0200_0000–0x0200_0FFF` | 互连按地址 `[31:12]` 译码 |
| NPU 寄存器 | `0x1000_0000–0x1FFF_FFFF` | 互连按地址 `[31:28]` 译码；寄存器模块使用地址 `[13:2]` 选字 |
| 系统控制 | `0x2000_0000–0x2FFF_FFFF` | 互连按地址 `[31:28]` 译码；控制模块使用地址 `[3:2]` 选字 |

### 默认参数与构建配置

`soc_top` 的 RTL 默认值包括 `SIZE=16`、`BUS_WIDTH=32`、`AXIL_DATA_WIDTH=32`、`IA_CACHE_BLOCKS=8`、`PS_FRAME_COUNT=SIZE`、`SHARED_BANK_BYTES=2048`、`SHARED_BANK_COUNT=0` 和 `AXI_READ_OUTSTANDING=4`。默认开启向量引擎、IS 模式、逐通道量化和 NPU 时钟门控。`CPU_AXI_READ_TIMING_BUFFER`、`CPU_AXI_WRITE_TIMING_BUFFER`、`NPU_AXI_TIMING_BUFFER` 和 `RAM_WRITE_TIMING_BUFFER` 默认开启，`BYPASS_RAM_PINGPONG=1`。

构建配置 `config/npu.mk` 当前设置 `SIZE=16`、`NPU_AXI_DATA_WIDTH=64`、`IA_CACHE_BLOCKS=2`、`PS_FRAME_COUNT=4`、`SHARED_BANK_BYTES=2048`、`SHARED_BANK_COUNT=9`、`IM2COL_CACHE_BYTES=4096` 和 `AXI_READ_OUTSTANDING=4`。这些配置通过具体构建入口传递，不能直接视为所有 `soc_top` 实例的参数值。软件可读取能力寄存器确定实际配置。

## NPU 寄存器

默认基地址为 `0x1000_0000`，寄存器为 32 位。下表的 RW 表示可读写，RO 表示提供只读数据，W1C 表示写入 1 清除。配置寄存器复位为零，`SHARED_IA_BANKS` 在共享存储能力有效时复位为 1，否则为 0。能力和常量寄存器的值由实例参数决定。寄存器模块按地址 `[13:2]` 选字，忽略低两位，在 NPU 地址窗口内每 16 KiB 镜像一次。在该 16 KiB 窗口内，未列出的字偏移读回零；空闲时写入未实现或只读地址没有寄存器更新，返回 `OKAY`。

| 偏移 | 名称 | 属性 | 含义 |
| --- | --- | --- | --- |
| `0x000` | `CTRL` | RW / 启动 | 控制字段，位定义见下表 |
| `0x004` | `STATUS` | RO / W1C | 状态字段，位 2 写 1 清除完成状态 |
| `0x008` | `WB_DATA` | RO | 最近完成任务的错误码，位 `[1:0]` |
| `0x010`、`0x014`、`0x018`、`0x01C` | `LHS_BASE`、`RHS_BASE`、`DST_BASE`、`BIAS_BASE` | RW | 操作数、输出、偏置的字节地址 |
| `0x020`、`0x024`、`0x028` | `K`、`N`、`M` | RW | 输出矩阵行数、每个结果的累加长度、输出矩阵列数 |
| `0x02C`、`0x030`、`0x034` | `LHS_STRIDE_B`、`RHS_STRIDE_B`、`DST_STRIDE_B` | RW | 左操作数行、右操作数列、输出行的字节步长 |
| `0x038`、`0x03C`、`0x040` | `LHS_ZP`、`RHS_ZP`、`DST_ZP` | RW | 有符号量化零点 |
| `0x044`、`0x048` | `Q_MULT`、`Q_SHIFT` | RW | 有符号逐张量量化乘数与移位量 |
| `0x04C`、`0x050` | `ACT_MIN`、`ACT_MAX` | RW | 有符号输出裁剪边界 |
| `0x054`、`0x058` | `IA_REUSE`、`W_REUSE` | RW | 输入激活和权重复用数量 |
| `0x05C` | `DATAFLOW` | RW | 位 0 选择数据流，与 `CTRL[3]` 对应同一配置位 |
| `0x060`、`0x064`、`0x068`、`0x06C` | `ROW_GROUPS`、`ROW_TAIL_TILES`、`COL_GROUPS`、`COL_TAIL_TILES` | RW | 流式维度与驻留维度的分组数及末组有效分块数 |
| `0x070` | `CONFIG_ABI` | RO | 固定值 2 |
| `0x074` | 卷积输入地址 | RW | `input_base` |
| `0x078` | 输入尺寸 | RW | `[31:16] input_w`，`[15:0] input_h` |
| `0x07C` | 输入通道 | RW | `[31:16] group_c`，`[15:0] input_c` |
| `0x080` | 分组偏移 | RW | `[15:0] group_offset` |
| `0x084`、`0x088`、`0x08C`、`0x090` | 卷积核、输出、步长、膨胀尺寸 | RW | 各自高 16 位为宽，低 16 位为高 |
| `0x094` | 填充 | RW | `[31:16] pad_left`，`[15:0] pad_top` |
| `0x098` | 输入偏移 | RW | 低 16 位为有符号 `input_offset`，读回时符号扩展 |
| `0x09C` | 卷积能力 | RO | 支持时为 `0x0001_0003`，IS 能力有效时另置位 2 |
| `0x0A0`、`0x0A4`、`0x0A8`、`0x0AC` | 卷积计数位置 | RO | 当前读回零 |
| `0x0B0` | `VECTOR_OP` | RW | `[3:0]` 运算类型，位 8 选择 16 位向量数据 |
| `0x0B4` | `VECTOR_LENGTH` | RW | 向量元素数 |
| `0x0B8` | `VECTOR_CAPS` | RO | 向量能力、PE 数量及深度卷积最大 tap 数 |
| `0x0BC`、`0x0C0`、`0x0C4` | `VECTOR_CYCLES`、`VECTOR_COMPUTE`、`VECTOR_DMA_WAIT` | RO | 当前读回零 |
| `0x0C8` | `POOL_MAX_TAPS` | RO | 支持向量引擎时的池化最大 tap 数，否则为零 |
| `0x0CC`、`0x0D0`、`0x0D4`、`0x0D8`、`0x0DC` | `ADD_INPUT1_MULT`、`ADD_INPUT1_SHIFT`、`ADD_INPUT2_MULT`、`ADD_INPUT2_SHIFT`、`ADD_LEFT_SHIFT` | RW | ADD 输入量化参数，有符号值 |
| `0x0E0` | `SOFTMAX_MAX_DEPTH` | RO | 支持向量引擎时的最大深度，否则为零 |
| `0x0E4` | `MATRIX_CAPS` | RO | 高至低字节依次为矩阵尺寸、部分和帧数、IA 缓存块数、能力位 |
| `0x0E8`、`0x0EC` | `MATRIX_PS_ROWS`、`MATRIX_OUTPUT_BANKS` | RO | 部分和行数；输出存储体数量的高、低 16 位分别对应 16 位和 8 位有符号结果 |
| `0x0F0`、`0x0F4` | `DMA_MAX_BYTES`、`AXI_DATA_BITS` | RO | DMA 单次最大字节数与 AXI 数据宽度 |
| `0x0FC` | `ID` | RO | 固定值 `0x4E50_5531` |
| `0x100`、`0x104` | `SHARED_TOTAL_BYTES`、`SHARED_BANK_BYTES` | RO | 共享存储总容量和单个存储体的容量；共享能力无效时为零 |
| `0x108` | `SHARED_IA_BANKS` | RW | 分配给输入的存储体数量，必须由 `SHARED_IA_BANK_MASK` 对应位允许 |
| `0x10C`、`0x110` | `SHARED_IA_BANK_MASK`、`PS_DIRECTORY_ROWS` | RO | 第一项的第 `n` 位为 1 时，表示允许分配 `n` 个输入存储体；第二项为部分和目录行数；共享能力无效时为零 |
| `0x120`、`0x124` | `PS_CONTROL`、`PS_CAPS` | RW、RO | 部分和帧调度控制字及能力 |
| `0x128`、`0x12C`、`0x130` | `PS_COMMANDS`、`PS_PRESSURE`、`PS_EARLY_FINISH` | RO | 当前读回零 |
| `0x134`、`0x138`、`0x13C` | `PS_POOL_BYTES`、`IA_CACHE_BYTES`、`IM2COL_CACHE_BYTES` | RO | 部分和存储、输入缓存和卷积缓存的容量；共享存储有效时，前两项随存储体分配数量变化 |

### 控制、状态与任务握手

| 寄存器位 | 含义 |
| --- | --- |
| `CTRL[0]` | 写 1 请求启动，读回为 0；仅在空闲且 `npu_sa_ready=1` 时接受 |
| `CTRL[7:1]` | 从低位至高位依次为 16 位输入、逐通道量化、IS 数据流、中断使能、16×8 格式、卷积使能、卷积缓存旁路 |
| `CTRL[10:8]` | 从低位至高位依次为向量引擎使能、左操作数分块打包、右操作数分块打包 |
| `STATUS[0]`、`[1]`、`[2]` | 分别为 `npu_sa_ready`、忙状态和完成保持位 |
| `STATUS[4:3]`、`[5]` | 最近错误码；位 5 恒为 1 |

空闲且 `npu_sa_ready=1` 时，写入 `CTRL[0]=1` 并允许更新最低 8 位，接口产生一个时钟周期的 `calc_start`，将忙状态设置为 1，并清除完成保持位和最近错误码。任务完成时 `npu_done_ready` 恒为 1，接收 `npu_done_valid` 后清除忙状态，将完成保持位设置为 1，并保存错误码。完成与新启动同时发生时，新启动优先。`irq = done_sticky && irq_enable`，写 `STATUS[2]=1` 可清除完成保持位；完成与清除同时发生时优先记录完成。运行期间除 `STATUS` 外的写入返回 `SLVERR`；空闲但 `npu_sa_ready=0` 时启动请求返回 `SLVERR`。共享存储体的分配数量无效时返回 `SLVERR`，并保持原值。

启用时钟门控时，`npu_axil_top` 保存启动请求并唤醒核心时钟，预热结束后以 `npu_core_calc_start` 提供请求，直到核心就绪并接收。关闭时钟门控时，`calc_start` 脉冲直接送到核心。

AXI-Lite 写地址和写数据分别通过各自的 `VALID && READY` 接收并保存，收齐后执行写入，`BVALID` 保持至 `BREADY` 握手；响应未接收前不接收下一笔写入。读地址经 `ARVALID && ARREADY` 接收，读数据与 `RVALID` 保持至 `RREADY` 握手。写字节由 `WSTRB` 控制；`CTRL` 第 0、1 字节分别更新其对应控制位，`STATUS` 清除要求 `WSTRB[0]`。保护属性输入未用于寄存器访问控制。读响应为 `OKAY`。

上述响应状态属于 AXI 接口行为。`pico_native_to_axi` 不向 PicoRV32 的原生存储接口传递 `RRESP` 和 `BRESP`，运行于该 CPU 的软件无法直接读取这些 AXI 响应码。

## UART 与系统控制寄存器

| 默认地址 | 属性 | 含义 |
| --- | --- | --- |
| `0x0200_0004` | RW | UART 分频值，写入使用字节使能；复位值为 1 |
| `0x0200_0008` | RW | UART 数据；发送忙时写入等待；接收缓存有效时读出数据并清除有效标志，缓存为空时读回 `0xFFFF_FFFF` |
| `0x2000_0000` | RW | `soc_status`；写入同时将 `soc_finish` 置 1 |
| `0x2000_0004` | RO | `soc_finish` 位 0 |
| `0x2000_0008` | RO | `cpu_trap` 位 0 |
| `0x2000_000C` | RW | `soc_progress` |

系统控制寄存器的状态、进度及完成标志复位为零；状态与进度写入按字节使能更新。UART 和系统控制接口分别保存写地址与数据并返回 AXI-Lite 响应。系统控制寄存器按地址 `[3:2]` 选择，UART 按地址 `[3:0]` 选择，因此多个地址可以访问同一寄存器。

## 分册索引

| 分册 | 内容 |
| --- | --- |
| [NPU 功能域索引](npu.md) | NPU 组成及各功能域的分册入口 |
| [卷积前端](conv.md) | 卷积输入展开与向量处理总览 |
| [卷积数据流](conv-stream.md) | im2col 数据流与辅助模块 |
| [卷积请求](conv-request.md) | 卷积读取请求与 AXI 读取 |
| [卷积向量处理](conv-vector.md) | 向量引擎及运算模块 |
| [数据加载器](loaders.md) | 输入、权重与偏置加载模块 |
| [DMA](dma.md) | 块传输、仲裁和窗口队列 |
| [DMA 缓存](dma-cache.md) | 卷积读取缓存和辅助模块 |
| [计算模块](compute.md) | 计算阵列和相关模块 |
| [缓冲模块](buffers.md) | 缓冲与共享存储 |
| [部分和压缩](ps_compact.md) | 部分和帧存储与自适应编码 |
| [控制模块](control.md) | 矩阵任务控制与部分和帧调度 |
| [NPU 顶层](top.md) | NPU 顶层与矩阵执行模块 |
| [写回模块](writeback.md) | 量化与输出写回 |
| [公共模块](common.md) | 通用 RTL 组件 |
| [SoC](soc.md) | 处理器、互连和外设 |
| [AXI 顶层](axi_top.md) | AXI 接口与本地存储封装 |

## 主要源文件

- [`soc_top.sv`](../../rtl/soc_top.sv)：系统连接和顶层参数。
- [`npu_axil_reg_if.sv`](../../rtl/axi_top/npu_axil_reg_if.sv)：NPU 寄存器、启动及完成状态。
- [`soc_axil_ctrl.sv`](../../rtl/soc/peripherals/soc_axil_ctrl.sv)、[`soc_axil_simpleuart.sv`](../../rtl/soc/peripherals/soc_axil_simpleuart.sv)：系统控制和 UART 接口。
- [`dsa_accel.h`](../../drivers/dsa_accel.h)：软件基地址、部分寄存器定义及矩阵接口。
- [`npu.mk`](../../config/npu.mk)：当前通用构建配置。

## 近期 RTL 时序、面积与 16 PE 利用率优化摘要

- **共享重量化并行度扩展**：`npu_top` 在 7 银行共享存储模式下将 `REQUANT_COMPUTE_LANES` 由固定 2 路调整为随向量配置自适应（8 PE 下默认 4 路、16 PE 下默认 8 路），显著缩短深度卷积重量化串行批次数。
- **向量引擎与写回优化**：`vector_engine_operand_store` 新增 16 PE 对齐直读通路并将全局池化单次突发容量 `pool_capacity` 由 `2*p_tile` 提升至 `4*p_tile`；`vector_pe` 移除 `low_difference` 的额外 DSP 绑定；`vector_writeback` 采用扁平打包向量与基 4 桶形移位器。
- **DMA 与窗口缓存关键路径压缩**：`conv_cache_request_path` 在 `p_demand_depth > 1` 时统一经响应队列寄存输出以切断缓存 BRAM 至 `axi_dual_block_dma` 输出寄存器的跨模块长组合路径；`axi_linear_block_dma` 将连续行合并乘加拆分为单拍快路径与两拍部分积流水。
- **im2col 前端、共享存储与调度优化**：`conv_descriptor_read_state` 采用 3 位分组单级标签比较，`conv_im2col_runtime_registers` 消除 `o_tile_done` 冗余优先级链；`ia_ps_shared_ram` 按存储体角色解耦仲裁并改用两级 4:1 读选择树；`requant_compute_lane` 与 `ps_window_scheduler` 通过分段进位选择与关键中间量寄存将最长组合深度压至 8~9 级。
