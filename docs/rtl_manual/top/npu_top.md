# NPU 顶层

下文的 IA 表示输入激活数据，kernel、bias 和 quant 分别表示驻留操作数、偏置和量化参数的读取客户端。WS 表示权重驻留数据流，IS 表示输入驻留数据流。L1 表示第一级片上输入缓存，ABI 表示软件与硬件之间的配置格式版本。

[返回 NPU 顶层索引](../top.md)

## 顶层结构

![NPU 顶层架构](../figures/system/npu_architecture.png)

[编辑顶层架构图](../figures/system/npu_architecture.drawio)

`npu_top` 接收外部任务配置，选择矩阵或向量计算，协调共享 DMA、可选操作数缓存和共享存储，并通过 AXI4 主接口访问外部存储。矩阵路径由 `npu_matrix_engine` 组织帧调度、操作数加载、阵列计算和输出处理；向量路径由条件生成的 `vector_engine` 执行。`axi_block_dma_arbiter` 为 IA、kernel、bias、quant、输出和向量访问分配 DMA 资源。读地址及响应经过 `npu_operand_cache_bridge`，写通道直接连接 DMA。

偏置路径由数据流和帧执行参数选择。在 WS 模式下，`p_frame_exec_enabled=0` 且偏置基地址非零时，保存的偏置送入计算核心；`p_frame_exec_enabled=1` 时，保存的偏置由输出处理模块与累加结果相加。IS 模式下，输出处理模块使用相应行的偏置标量。

### 顶层接口

`npu_top` 每个端口的方向、声明和作用见[模块端口参考](#npu_top)。

各 AXI 通道在对应 `valid && ready` 的上升沿传输。`npu_top` 的配置是直接输入端口；寄存器和 AXI-Lite 接口位于外层。默认参数包括 `SIZE=16`、`BUS_WIDTH=32`、`REG_WIDTH=32`、`IA_CACHE_BLOCKS=4`、`IM2COL_CACHE_BYTES=4096`、`CONV_CACHE_WAYS=2`、`CONV_LINE_BYTES=128`；`CONV_CACHE_SETS` 默认为 `IM2COL_CACHE_BYTES / (CONV_CACHE_WAYS * CONV_LINE_BYTES)`。编译宏及实例参数会改变可用路径。

### 任务和错误时序

1. `task_accept_conditions` 汇总控制器、帧调度器、向量引擎、缓存、预取、DMA/卷积空闲及配置阶段状态，经 `task_accept_ready` 寄存后参与 `sa_ready` 生成。接收新任务或进入中止过程时清除已保存的接收允许标志。
2. `calc_start && sa_ready` 的上升沿保存打包选择、卷积配置、部分和控制以及向量任务状态。矩阵配置通过三个有效阶段和容量计算阶段准备。其他任务输入须遵守外部配置接口在执行期间保持稳定的要求。
3. 正常矩阵完成须等待操作数缓存、帧预取和卷积相关活动空闲；向量完成须等待引擎完成及共享存储空闲。`task_completion_pending` 寄存完成事件，`done_valid` 在 `done_ready` 接收前保持。
4. `task_fault` 触发 `AB_IDLE → AB_DRAIN → AB_RESET → AB_DONE`。排空等待 DMA 空闲、卷积空闲和操作数缓存空闲，随后复位内部核心，并在 `AB_DONE` 保持完成响应至 `done_ready`。总线或卷积错误使用 `2'b11`，其他被该中止控制器捕获的故障使用 `2'b10`；不支持的向量请求返回 `2'b01`。普通矩阵和向量的其他错误码由各自控制器提供。

以下为矩阵任务接收示例。图中 `cfg_valid_q` 各阶段在后级空闲时逐周期推进；接收边沿后，接收允许标志寄存器清零，`sa_ready` 随之降低。图中仅表示一次任务接收，配置提交还需等待容量计算阶段完成和控制器就绪。

![矩阵任务接收时序](../figures/top/task_start.png)

[时序源文件](../figures/top/task_start.json5) · [SVG](../figures/top/task_start.svg) · [离线编辑页面](../figures/top/task_start.html)

以下为无故障的普通矩阵任务完成示例。内部完成条件有效后，在下一上升沿保存 `task_completion_pending`，并产生 `done_valid`；示例中 `done_ready` 延迟两个周期，完成状态在握手边沿保持有效并于其后清除。实际任务耗时和外部等待时间由运行条件决定。

![普通任务完成握手时序](../figures/top/task_completion.png)

[时序源文件](../figures/top/task_completion.json5) · [SVG](../figures/top/task_completion.svg) · [离线编辑页面](../figures/top/task_completion.html)

![任务接收条件](../figures/top/task-accept-flow.png)

[编辑任务接收条件图](../figures/top/task-accept-flow.drawio)

该图描述确定的二值输入。启用 `p_exclusive_vector` 时，图中的判断还要求已保存的接收允许标志与向量运行状态满足模块使用的互斥条件。

无故障时，`i_accept_ready && i_abort_idle` 决定是否可以接收任务；硬件支持向量运算，并且 `i_calc_start && o_ready && i_vector_enable && !i_conv_enable` 时，模块输出 `o_vector_start`。

## 模块端口

类型、位宽、数组维度及默认输入值使用 RTL 原始表达式。

### `npu_top`

来源：[`npu_top.sv`](../../../rtl/npu/top/npu_top.sv)。

| 方向 | 端口声明 | 含义 |
| --- | --- | --- |
| input | `wire logic clk` | 系统时钟 |
| input | `wire logic rst_n` | 异步复位，低有效 |
| input | `wire logic cfg_operand_fetch64` | 0：16 字节扇区；1：64 字节读取范围。 |
| input | `wire logic cfg_lhs_tile_packed = 1'b0` | 左操作数采用分块打包存储。 |
| input | `wire logic cfg_rhs_tile_packed = 1'b0` | 右操作数采用分块打包存储。 |
| input | `wire logic cfg_conv_enable = 1'b0` | 启用卷积窗口展开。 |
| input | `wire conv_im2col_pkg::conv_cfg_t cfg_conv = '0` | 卷积的图像、卷积核及步长配置。 |
| input | `wire logic cfg_vector_enable = 1'b0` | 启用向量计算任务。 |
| input | `wire vector_engine_pkg::vector_engine_cfg_t cfg_vector = '0` | 向量运算及其地址配置。 |
| input | `wire logic calc_start` | 提交任务请求，与 `sa_ready` 同时有效的上升沿接收任务。 |
| input | `wire logic cfg_16bits_ia` | 使用 16 位 IA 数据 |
| input | `wire logic cfg_16x8` | TFLM 16 位激活、8 位权重、32 位偏置和 16 位输出。 |
| input | `wire logic cfg_dataflow_mode` | 0: WS, 1: IS 请求的数据流模式，置位选择输入驻留。 |
| input | `wire logic [REG_WIDTH-1:0] cfg_ia_reuse_num` | IA L1 组复用深度，ABI 2: 外部写入最终生效值，0 非法 |
| input | `wire logic [REG_WIDTH-1:0] cfg_w_reuse_num` | W 侧复用窗口，ABI 2: 外部写入最终生效值，0 非法 |
| input | `wire logic [REG_WIDTH-1:0] cfg_row_groups` | 流式维度的分块组数，WS 对应输出行，IS 对应输出列。 |
| input | `wire logic [REG_WIDTH-1:0] cfg_row_tail_tiles` | 最后一个流式维度分组的有效分块数。 |
| input | `wire logic [REG_WIDTH-1:0] cfg_col_groups` | 驻留维度的分块组数，WS 对应输出列，IS 对应输出行。 |
| input | `wire logic [REG_WIDTH-1:0] cfg_col_tail_tiles` | 最后一个驻留维度分组的有效分块数。 |
| input | `wire logic [31:0] cfg_ps_control = 32'd0` | 部分和容量及存储格式控制字段。 |
| input | `wire logic [31:0] cfg_shared_ia_banks = 32'd0` | 为输入激活分配的共享存储分组数。 |
| output | `logic sa_ready` | 指示当前允许接收任务请求。 |
| output | `logic       done_valid` | 指示任务完成响应有效，直至与 `done_ready` 握手。 |
| input | `wire logic       done_ready` | 指示调用方可接收任务完成响应。 |
| output | `logic [1:0] err_code` | 任务完成响应携带的状态码。 |
| input | `wire logic [REG_WIDTH-1:0] lhs_base` | A 起始地址（MULT_LHS_PTR） |
| input | `wire logic [REG_WIDTH-1:0] rhs_base` | 右操作数的起始字节地址（MULT_RHS_PTR）。 |
| input | `wire logic [REG_WIDTH-1:0] dst_base` | C 起始地址（MULT_DST_PTR） |
| input | `wire logic [REG_WIDTH-1:0] bias_base` | 32 位偏置起始地址，0 表示不使用偏置（MULT_BIAS_PTR）。 |
| input | `wire logic signed [REG_WIDTH-1:0] lhs_zp` | A 零点（MULT_LHS_OFFSET） |
| input | `wire logic signed [REG_WIDTH-1:0] rhs_zp` | B 零点（MULT_RHS_OFFSET） |
| input | `wire logic signed [REG_WIDTH-1:0] dst_zp` | C 零点（MULT_DST_OFFSET） |
| input | `wire logic signed [REG_WIDTH-1:0] q_mult_pt` | 逐张量量化乘数；逐通道模式下为乘数数组的字节地址。 |
| input | `wire logic signed [REG_WIDTH-1:0] q_shift_pt` | 逐张量量化移位量，正值表示右移；逐通道模式下为移位数组的字节地址。 |
| input | `wire logic                        use_per_channel` | 1：逐通道量化；0：逐张量量化。 |
| input | `wire logic [REG_WIDTH-1:0] k` | IA 矩阵行数 |
| input | `wire logic [REG_WIDTH-1:0] n` | IA 矩阵列数 = W 矩阵行数 |
| input | `wire logic [REG_WIDTH-1:0] m` | W 矩阵列数 |
| input | `wire logic [REG_WIDTH-1:0] lhs_row_stride_b` | A 行步长（MULT_LHS_COLS_OFFSET） |
| input | `wire logic [REG_WIDTH-1:0] dst_row_stride_b` | C 行步长（MULT_ROW_ADDR_OFFSET） |
| input | `wire logic [REG_WIDTH-1:0] rhs_col_stride_b` | 转置后 B 的列步长（MULT_RHS_ROW_STRIDE） |
| input | `wire logic signed [REG_WIDTH-1:0] act_min` | (MULT_ACT_MIN) 输出激活值的下限。 |
| input | `wire logic signed [REG_WIDTH-1:0] act_max` | (MULT_ACT_MAX) 输出激活值的上限。 |
| output | `logic                   m_axi_arvalid` | AXI 主接口：读地址请求有效。 |
| input | `wire logic                   m_axi_arready` | AXI 主接口：能够接收读地址请求。 |
| output | `logic [  REG_WIDTH-1:0] m_axi_araddr` | AXI 主接口：读事务起始字节地址。 |
| output | `logic [            7:0] m_axi_arlen` | AXI 主接口：读突发的传输拍数减一。 |
| output | `logic [            2:0] m_axi_arsize` | AXI 主接口：每拍读取字节数的二进制对数。 |
| output | `logic [            1:0] m_axi_arburst` | AXI 主接口：读事务的突发类型。 |
| input | `wire logic                   m_axi_rvalid` | AXI 主接口：返回的读取数据有效。 |
| output | `logic                   m_axi_rready` | AXI 主接口：能够接收读取响应。 |
| input | `wire logic [  BUS_WIDTH-1:0] m_axi_rdata` | AXI 主接口：读取响应的数据。 |
| input | `wire logic [            1:0] m_axi_rresp` | AXI 主接口：读取响应的状态编码。 |
| input | `wire logic                   m_axi_rlast` | AXI 主接口：当前读突发的最后一拍。 |
| output | `logic                   m_axi_awvalid` | AXI 主接口：写地址请求有效。 |
| input | `wire logic                   m_axi_awready` | AXI 主接口：能够接收写地址请求。 |
| output | `logic [  REG_WIDTH-1:0] m_axi_awaddr` | AXI 主接口：写事务起始字节地址。 |
| output | `logic [            7:0] m_axi_awlen` | AXI 主接口：写突发的传输拍数减一。 |
| output | `logic [            2:0] m_axi_awsize` | AXI 主接口：每拍写入字节数的二进制对数。 |
| output | `logic [            1:0] m_axi_awburst` | AXI 主接口：写事务的突发类型。 |
| output | `logic                   m_axi_wvalid` | AXI 主接口：写入数据有效。 |
| input | `wire logic                   m_axi_wready` | AXI 主接口：能够接收写入数据。 |
| output | `logic [  BUS_WIDTH-1:0] m_axi_wdata` | AXI 主接口：写入的数据。 |
| output | `logic [BUS_WIDTH/8-1:0] m_axi_wstrb` | AXI 主接口：各字节的写入使能。 |
| output | `logic                   m_axi_wlast` | AXI 主接口：当前写突发的最后一拍。 |
| input | `wire logic                   m_axi_bvalid` | AXI 主接口：写事务的完成响应有效。 |
| output | `logic                   m_axi_bready` | AXI 主接口：能够接收写完成响应。 |
| input | `wire logic [            1:0] m_axi_bresp` | AXI 主接口：写事务完成状态编码。 |

### 共享重量化通道数配置

在 7 银行共享存储（`SHARED_RAM_ENABLED && SHARED_PHYSICAL_BANKS < 8`）模式下，`REQUANT_COMPUTE_LANES` 根据向量 PE 规模自动匹配：16 PE 配置下默认启用 8 路并行重量化，8 PE 配置下默认启用 4 路并行重量化，以在 65k LUT 面积预算内提升深度卷积输出吞吐。
