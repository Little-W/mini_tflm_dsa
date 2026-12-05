# AXI 接口与本地存储封装

## 范围与层次

本节对应 `rtl/axi_top` 中的三个模块。`axil_top_with_ram` 实例化 `npu_axil_top` 和 `soc_axi_ram`；`npu_axil_top` 实例化 `npu_axil_reg_if` 与 `npu_top`。图中双向箭头表示两个方向的通道或控制与状态信号，并非单根双向信号。

![AXI 封装接口与连接](figures/axi_top/hierarchy-ports.png)

可编辑图源：[hierarchy-ports.drawio](figures/axi_top/hierarchy-ports.drawio)。`npu_top` 向寄存器接口返回 `npu_sa_ready`、`npu_done_valid` 和 `npu_err_code`；`npu_done_ready` 沿相反方向传递。

写地址与写数据分开到达、响应等待接收及启动完成的交互，见[顶层寄存器时序用例](timing/top-control.md)。

## 共同 AXI-Lite 接口

下表信号均以对应模块为参照。`A=AXIL_ADDR_WIDTH`，`D=AXIL_DATA_WIDTH`。三个模块均具有该接口。

| 信号 | 方向 | 宽度 | 功能 |
|---|---|---:|---|
| `clk` | 输入 | 1 | 模块工作时钟。 |
| `rst_n` | 输入 | 1 | 低电平有效异步复位。 |
| `s_axil_awaddr` | 输入 | A | 写地址。 |
| `s_axil_awprot` | 输入 | 3 | 写访问保护属性，寄存器接口不使用该属性。 |
| `s_axil_awvalid` | 输入 | 1 | 写地址有效。 |
| `s_axil_awready` | 输出 | 1 | 可以接收写地址。 |
| `s_axil_wdata` | 输入 | D | 写数据。 |
| `s_axil_wstrb` | 输入 | D/8 | 写入字节使能。 |
| `s_axil_wvalid` | 输入 | 1 | 写数据有效。 |
| `s_axil_wready` | 输出 | 1 | 可以接收写数据。 |
| `s_axil_bresp` | 输出 | 2 | 写响应状态。 |
| `s_axil_bvalid` | 输出 | 1 | 写响应有效。 |
| `s_axil_bready` | 输入 | 1 | 写响应接收许可。 |
| `s_axil_araddr` | 输入 | A | 读地址。 |
| `s_axil_arprot` | 输入 | 3 | 读访问保护属性，寄存器接口不使用该属性。 |
| `s_axil_arvalid` | 输入 | 1 | 读地址有效。 |
| `s_axil_arready` | 输出 | 1 | 可以接收读地址。 |
| `s_axil_rdata` | 输出 | D | 读数据。 |
| `s_axil_rresp` | 输出 | 2 | 读响应状态。 |
| `s_axil_rvalid` | 输出 | 1 | 读响应有效。 |
| `s_axil_rready` | 输入 | 1 | 读响应接收许可。 |

## `npu_axil_reg_if`

此模块保存配置、接收任务完成信息，并提供状态和中断。除共同接口外：

下表中的 WS 表示权重驻留数据流，IS 表示输入驻留数据流，分别在计算阵列中保留权重和输入。ADD 表示逐元素加法，IRQ 表示中断请求，ABI 表示软件与硬件之间的配置格式版本。

| 信号 | 方向及宽度 | 功能 |
|---|---|---|
| `calc_start` | 输出，1 | 接受启动写入后输出一个时钟周期的启动信号。 |
| `cfg_conv_enable` | 输出，1 | 启用卷积输入展开。 |
| `cfg_vector_enable` | 输出，1 | 选择向量计算任务。 |
| `cfg_vector_op` | 输出，4 | 向量操作编码。 |
| `cfg_vector_s16` | 输出，1 | 选择 16 位向量数据格式。 |
| `cfg_vector_length` | 输出，32 | 向量元素总数。 |
| `cfg_add_input1_multiplier` | 输出，有符号 32 | ADD 第一输入的量化乘数。 |
| `cfg_add_input1_shift` | 输出，有符号 32 | ADD 第一输入的量化移位量。 |
| `cfg_add_input2_multiplier` | 输出，有符号 32 | ADD 第二输入的量化乘数。 |
| `cfg_add_input2_shift` | 输出，有符号 32 | ADD 第二输入的量化移位量。 |
| `cfg_add_left_shift` | 输出，有符号 32 | ADD 输入共同使用的左移位数。 |
| `cfg_conv` | 输出，`conv_im2col_pkg::conv_cfg_t` | 卷积几何和地址配置。 |
| `cfg_16bits_ia` | 输出，1 | 输入激活采用 16 位元素。 |
| `cfg_16x8` | 输出，1 | 选择 16 位输入和 8 位权重格式。 |
| `cfg_dataflow_mode` | 输出，1 | 数据流模式：0 为 WS，1 为 IS。 |
| `cfg_lhs_tile_packed` | 输出，1 | 左操作数按矩阵分块连续存放。 |
| `cfg_rhs_tile_packed` | 输出，1 | 右操作数按矩阵分块连续存放。 |
| `use_per_channel` | 输出，1 | 启用逐通道量化参数。 |
| `cfg_ia_reuse_num` | 输出，`REG_WIDTH` | 输入激活分块的复用数量。 |
| `cfg_w_reuse_num` | 输出，`REG_WIDTH` | 权重分块的复用数量。 |
| `cfg_row_groups` | 输出，`REG_WIDTH` | 流式维度的分块组数；WS 对应输出行，IS 对应输出列。 |
| `cfg_row_tail_tiles` | 输出，`REG_WIDTH` | 最后一个流式维度分组的有效分块数。 |
| `cfg_col_groups` | 输出，`REG_WIDTH` | 驻留维度的分块组数；WS 对应输出列，IS 对应输出行。 |
| `cfg_col_tail_tiles` | 输出，`REG_WIDTH` | 最后一个驻留维度分组的有效分块数。 |
| `cfg_ps_control` | 输出，32 | 部分和帧调度控制字。 |
| `cfg_shared_ia_banks` | 输出，32 | 分配给输入激活的共享存储块数量。 |
| `lhs_base` | 输出，`REG_WIDTH` | 左操作数起始字节地址。 |
| `rhs_base` | 输出，`REG_WIDTH` | 右操作数起始字节地址。 |
| `dst_base` | 输出，`REG_WIDTH` | 输出矩阵起始字节地址。 |
| `bias_base` | 输出，`REG_WIDTH` | 偏置起始字节地址。 |
| `lhs_zp` | 输出，有符号 `REG_WIDTH` | 左操作数量化零点。 |
| `rhs_zp` | 输出，有符号 `REG_WIDTH` | 右操作数量化零点。 |
| `dst_zp` | 输出，有符号 `REG_WIDTH` | 输出量化零点。 |
| `q_mult_pt` | 输出，有符号 `REG_WIDTH` | `use_per_channel=0` 时为逐张量量化乘数；`use_per_channel=1` 时为逐通道乘数表的首地址。 |
| `q_shift_pt` | 输出，有符号 `REG_WIDTH` | `use_per_channel=0` 时为逐张量量化移位量；`use_per_channel=1` 时为逐通道移位表的首地址。 |
| `k` | 输出，`REG_WIDTH` | 输出矩阵行数。 |
| `n` | 输出，`REG_WIDTH` | 矩阵乘法的累加维度长度。 |
| `m` | 输出，`REG_WIDTH` | 输出矩阵列数。 |
| `lhs_row_stride_b` | 输出，`REG_WIDTH` | 左操作数相邻行的字节步长。 |
| `rhs_col_stride_b` | 输出，`REG_WIDTH` | 右操作数相邻列的字节步长。 |
| `dst_row_stride_b` | 输出，`REG_WIDTH` | 输出矩阵相邻行的字节步长。 |
| `act_min` | 输出，有符号 `REG_WIDTH` | 输出激活裁剪下限。 |
| `act_max` | 输出，有符号 `REG_WIDTH` | 输出激活裁剪上限。 |
| `npu_sa_ready` | 输入，1 | 核心可接收新任务。 |
| `npu_done_valid` | 输入，1 | 任务完成状态有效。 |
| `npu_err_code` | 输入，2 | 本次任务错误码。 |
| `npu_done_ready` | 输出，1 | 完成信息接收许可，恒为 1。 |
| `irq` | 输出，1 | 完成中断请求。 |
| `npu_busy` | 输出，1 | 任务正在执行。 |
| `status_bits` | 输出，32 | 汇总任务和接口状态。 |

写地址和写数据分别在各自 `valid && ready` 时缓存，二者均已缓存且当前没有待接收写响应时提交写入。响应保持至 `bvalid && bready`。读地址在 `arvalid && arready` 时采样，读数据和 `rvalid` 随后保持至 `rvalid && rready`。保护属性未参与译码。地址使用 `[13:2]` 作为字地址；未知读地址返回零，读响应为 `OKAY`。

### AXI-Lite 时序示例

以下两幅图取自同一完整时序图，分别展示时刻 0 至 6 和 5 至 12。

![AXI-Lite 启动时序](figures/axi_top/axil-start-completion-early.png)

![AXI-Lite 完成时序](figures/axi_top/axil-start-completion-late.png)

[完整时序图](figures/axi_top/axil-start-completion.png) · [可编辑 WaveJSON](figures/axi_top/axil-start-completion.json5) · [SVG](figures/axi_top/axil-start-completion.svg) · [离线编辑页面](figures/axi_top/axil-start-completion.html)

图中每格表示一个 `clk` 周期，信号在每格末尾的上升沿采样。示例中写地址和写数据分别在时刻 2 和 3 接收；在时刻 4 提交写入，随后 `calc_start`、`npu_busy` 和 `s_axil_bvalid` 有效。假设写入的 `CTRL[0]` 和 `s_axil_wstrb[0]` 均为 1，且核心已准备好。响应在 `s_axil_bready` 置位前保持，时刻 7 完成写响应握手。时刻 10 完成任务握手，随后忙状态清除，完成标志置位。`done_sticky` 为寄存器接口内部状态。斜线区域表示图中未限定的值；核心启动后的 `npu_sa_ready` 随执行状态变化。任务完成时间由执行过程决定，图中等待长度仅为示例；写地址与数据到达顺序和响应背压时长也可变化。

![AXI-Lite 读取时序](figures/axi_top/axil-read.png)

[可编辑 WaveJSON](figures/axi_top/axil-read.json5) · [SVG](figures/axi_top/axil-read.svg) · [离线编辑页面](figures/axi_top/axil-read.html)

读地址在时刻 2 接收，寄存的 `s_axil_rvalid` 和 `s_axil_rdata` 随后有效；主设备在时刻 5 接收响应。响应数据在等待期间保持，背压时长可变化。两幅图均展示复位释放后的正常事务。

`CTRL` 位 0 写 1 且最低字节使能有效、核心准备好且模块空闲时启动；启动同时设置忙、清除完成标志和上次错误。执行中除 `STATUS` 外的写入返回 `SLVERR`；核心未准备好时的启动写入也返回 `SLVERR`。`STATUS` 位 2 支持写 1 清除完成标志。完成握手设置完成标志、清除忙并保存错误码；完成与清除同时发生时完成置位优先。`irq = done_sticky && irq_enable`，软件可通过 `STATUS` 清除中断来源。

### 寄存器字节偏移

| 偏移 | 内容 |
|---|---|
| `0x000`, `0x004`, `0x008` | `CTRL`、`STATUS`、最近完成错误码。`STATUS[0]` 为核心准备好，`[1]` 为忙，`[2]` 为完成标志，`[4:3]` 为错误码，`[5]` 恒为 1。 |
| `0x010`–`0x01c` | `lhs_base`、`rhs_base`、`dst_base`、`bias_base`。 |
| `0x020`–`0x034` | `k`、`n`、`m` 和左、右、输出步长。 |
| `0x038`–`0x050` | 三个零点、量化乘数、量化移位和裁剪上下限。 |
| `0x054`–`0x06c` | 输入与权重复用、数据流、行列分组及尾组尺寸。 |
| `0x070` | 配置 ABI 版本，读出 2。 |
| `0x074`–`0x098` | 卷积输入基地址、尺寸、通道、分组偏移、卷积核、输出、步长、扩张、填充和输入偏移。每个尺寸对的高、低 16 位顺序见源文件的读回拼接。 |
| `0x09c`–`0x0ac` | 卷积能力及保留统计字。 |
| `0x0b0`–`0x0e0` | 向量操作、长度、能力、保留统计、池化限制、加法量化参数和 Softmax 限制。 |
| `0x0e4`–`0x0f4` | 矩阵能力、部分和行数、输出存储体数量、DMA 最大字节数及 AXI 数据宽度。 |
| `0x0fc` | 标识值 `0x4e505531`。 |
| `0x100`–`0x110` | 共享存储容量、单个存储体的容量、分配数量、合法数量掩码及目录行数。 |
| `0x120`–`0x13c` | 部分和控制、能力、保留统计、部分和池、输入缓存和卷积缓存容量。 |

`CTRL[1:10]` 依次控制 16 位输入、逐通道量化、数据流、IRQ 使能、16×8 格式、卷积、缓存旁路、向量、左分块布局和右分块布局；位 0 为启动写入。共享存储体数量仅在能力允许且数量对应掩码有效时更新，否则写响应为 `SLVERR`。参数决定能力字段和可用容量；配置寄存器按字节使能写入。

## `npu_axil_top`

模块将寄存器输出组合成向量配置，连接 NPU 核心，并向外提供 AXI 主接口、`irq` 和 `npu_busy`。共同 AXI-Lite 接口见上表。AXI 主接口如下，地址宽度为 `AXI_ADDR_WIDTH`，数据宽度为 `BUS_WIDTH`。

| 信号 | 方向及宽度 | 功能 |
|---|---|---|
| `m_axi_arvalid` | 输出，1 | 读地址有效。 |
| `m_axi_arready` | 输入，1 | 读地址接收许可。 |
| `m_axi_araddr` | 输出，`AXI_ADDR_WIDTH` | 读地址。 |
| `m_axi_arcache` | 输出，4 | 读事务缓存属性。 |
| `m_axi_arprot` | 输出，3 | 读访问保护属性。 |
| `m_axi_arlock` | 输出，2 | 读事务锁定属性。 |
| `m_axi_arburst` | 输出，2 | 读突发地址模式。 |
| `m_axi_arlen` | 输出，8 | 读突发拍数减一。 |
| `m_axi_arsize` | 输出，3 | 每次读传输字节数的以二为底对数。 |
| `m_axi_awvalid` | 输出，1 | 写地址有效。 |
| `m_axi_awready` | 输入，1 | 写地址接收许可。 |
| `m_axi_awaddr` | 输出，`AXI_ADDR_WIDTH` | 写地址。 |
| `m_axi_awcache` | 输出，4 | 写事务缓存属性。 |
| `m_axi_awprot` | 输出，3 | 写访问保护属性。 |
| `m_axi_awlock` | 输出，2 | 写事务锁定属性。 |
| `m_axi_awburst` | 输出，2 | 写突发地址模式。 |
| `m_axi_awlen` | 输出，8 | 写突发拍数减一。 |
| `m_axi_awsize` | 输出，3 | 每次写传输字节数的以二为底对数。 |
| `m_axi_rvalid` | 输入，1 | 读响应有效。 |
| `m_axi_rready` | 输出，1 | 读响应接收许可。 |
| `m_axi_rdata` | 输入，`BUS_WIDTH` | 读取数据。 |
| `m_axi_rresp` | 输入，2 | 读响应状态。 |
| `m_axi_rlast` | 输入，1 | 读突发最后一拍。 |
| `m_axi_wvalid` | 输出，1 | 写数据有效。 |
| `m_axi_wready` | 输入，1 | 写数据接收许可。 |
| `m_axi_wdata` | 输出，`BUS_WIDTH` | 写入数据。 |
| `m_axi_wstrb` | 输出，`BUS_WIDTH/8` | 写入字节使能。 |
| `m_axi_wlast` | 输出，1 | 写突发最后一拍。 |
| `m_axi_bvalid` | 输入，1 | 写响应有效。 |
| `m_axi_bready` | 输出，1 | 写响应接收许可。 |
| `m_axi_bresp` | 输入，2 | 写响应状态。 |
| `irq` | 输出，1 | 完成中断请求。 |
| `npu_busy` | 输出，1 | 任务正在执行。 |

AXI 各通道在 `valid && ready` 的上升沿传输。`arcache` 和 `awcache` 固定为 `0011`，保护属性固定为零；`arlock` 和 `awlock` 在 `npu_busy` 有效时为 `01`。核心地址与外部地址宽度不同时进行零扩展或截断。开启时钟门控时，启动请求会保持到核心接收，并在启动前留出唤醒周期；任务完成后，等待核心就绪且 AXI 空闲再撤销时钟请求。关闭门控时，核心使用 `clk`，启动信号直接传递。

## `axil_top_with_ram`

模块对外暴露共同 AXI-Lite 接口和下列端口：

| 信号 | 方向 | 宽度 | 功能 |
|---|---|---:|---|
| `irq` | 输出 | 1 | NPU 完成中断请求。 |
| `mem_reload_req` | 输入 | 1 | 传给 `soc_axi_ram` 的仿真存储初始化数据重载请求。 |
| `npu_busy` | 输出 | 1 | NPU 正在执行任务。 |

内部 AXI 主接口直接连接 RAM。`MEM_DP * 32 / BUS_WIDTH` 指定 RAM 深度，`MEM_PATH`、`MEM_WORD_WIDTH`、`MEM_INIT_EN` 控制初始化。其余参数配置计算规模、缓存、向量引擎、DMA 和时钟门控；具体默认值以模块参数声明为准。AXI-Lite 访问、任务启动及完成时序与 `npu_axil_top` 一致。
