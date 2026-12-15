# AXI 接口与本地存储封装

## 范围与层次

本节对应 `rtl/axi_top/` 目录中的五个源文件（共 3,399 行）：`npu_axil_reg_if.sv`（1,339 行）、`npu_cmd_fetcher.sv`（343 行）、`npu_local_sram_router.sv`（475 行）、`npu_axil_top.sv`（971 行，内部折叠 16 位空间状态捕获模块 `s16_status_capture`）与 `axil_top_with_ram.sv`（271 行）。其中 `axil_top_with_ram` 实例化 `npu_axil_top` 与行为主存储器 `soc_axi_ram`；`npu_axil_top` 实例化 `npu_axil_reg_if`、`npu_cmd_fetcher`、`npu_local_sram_router`、`s16_status_capture` 与计算主体 `npu_top`。图中双向箭头表示两个方向的通道或控制与状态信号，并非单根双向信号。

![AXI 顶层封装模块层次与通道互连结构](figures/axi_top/hierarchy-ports.png)

可编辑图源：[hierarchy-ports.drawio](figures/axi_top/hierarchy-ports.drawio)。`npu_top` 向寄存器接口返回 `npu_sa_ready`、`npu_done_valid` 和 `npu_err_code`；`npu_done_ready` 沿相反方向传递。写地址与写数据分开到达、响应等待接收及启动完成的交互见 [顶层寄存器时序用例](timing/top-control.md)。

## 共同 AXI-Lite 接口

下表信号均以对应模块为参照。`A=AXIL_ADDR_WIDTH`（默认 16），`D=AXIL_DATA_WIDTH`（固定 32）。`npu_axil_reg_if`、`npu_axil_top` 与 `axil_top_with_ram` 三个模块均具有该接口。

| 信号 | 方向 | 宽度 | 功能 |
| --- | --- | ---: | --- |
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

`rtl/axi_top/npu_axil_reg_if.sv` 保存全部算子配置与控制寄存器、接收来自处理器 AXI-Lite 接口与内部命令流提取器的寄存器写入、锁存任务完成状态，并汇总输出中断与忙标志。下表中的 WS 表示权重驻留数据流，IS 表示输入驻留数据流，ADD 表示逐元素加法，IRQ 表示中断请求，ABI 表示软件与硬件之间的配置格式版本，ZO 表示零阶优化片上扰动。

| 信号分组 | 代表信号（方向与宽度） | 功能 |
| --- | --- | --- |
| 任务启动与状态 | `calc_start`（输出，1）、`npu_sa_ready`（输入，1）、`npu_done_valid`（输入，1）、`npu_err_code`（输入，2）、`npu_done_ready`（输出，1，恒为 1）、`irq`（输出，1）、`npu_busy`（输出，1）、`status_bits`（输出，32） | 产生单拍启动脉冲，接收完成握手与错误码，生成汇总状态与中断请求。 |
| 矩阵与量化配置 | `lhs_base`、`rhs_base`、`dst_base`、`bias_base`、`k`、`n`、`m`、`lhs_row_stride_b`、`rhs_col_stride_b`、`dst_row_stride_b`、`lhs_zp`、`rhs_zp`、`dst_zp`、`q_mult_pt`、`q_shift_pt`、`act_min`、`act_max`（均为输出，32 位） | 矩阵乘法基地址、维度、步长、量化零点、尺度参数与裁剪上下限。 |
| 数据流与卷积配置 | `cfg_16bits_ia`、`cfg_16x8`、`cfg_dataflow_mode`、`cfg_lhs_tile_packed`、`cfg_rhs_tile_packed`、`use_per_channel`、`cfg_conv_enable`、`cfg_conv`（`conv_im2col_pkg::conv_cfg_t`） | 控制数据格式、WS/IS 数据流、分块打包布局与卷积展开几何参数。 |
| 向量与 16 位状态 | `cfg_vector_enable`、`cfg_vector_op[3:0]`、`cfg_vector_s16`、`cfg_vector_length`、`cfg_add_input1/2_multiplier`、`cfg_add_input1/2_shift`、`cfg_add_left_shift`、`i_vector_s16_status[4:0]`（输入） | 控制 VCE 算子与量化参数，并将 16 位空间任务捕获状态映射至只读寄存器 `0x114`。 |
| 共享存储与部分和 | `cfg_ps_control`（输出，32）、`cfg_shared_ia_banks`（输出，32）、`cfg_shared_scratch_banks`（输出，32）、`o_local_sram_bytes`（输出，32） | 控制部分和（PS）工作模式及输入激活（IA）、部分和与跨层片上共享暂存区的三路物理存储体分区。 |
| 零阶优化与写回融合 | `cfg_zo_en`、`cfg_zo_sign`、`cfg_zo_eps`、`cfg_zo_seed`、`o_zo_seed_load_pulse`、`cfg_fuse_add_en`、`cfg_fuse_rhs_base`、`cfg_fuse_in1_zp`、`cfg_fuse_in2_zp`、`cfg_fuse_out_zp`、`cfg_fuse_out_mult`、`cfg_fuse_s0/s1/s2_shift`、`cfg_fuse_act_min/max` | 配置零阶优化扰动种子与 F1-A `Conv2D + ADD_S8` 写回残差融合通路。 |
| 硬件命令流提取接口 | `o_cmd_start_pulse`、`o_cmd_base_addr[31:0]`、`o_cmd_count[15:0]`、`i_cmd_busy`、`i_cmd_done_pulse`、`i_cmd_err_code[1:0]`、`i_cmd_rem[15:0]`、`i_cmd_wr_valid`、`i_cmd_wr_idx[6:0]`、`i_cmd_wr_data[31:0]` | 启动并监控 `npu_cmd_fetcher`，接收来自提取器的单拍内部寄存器写请求。 |

### 时序与面积瘦身机制

为满足 Artix-7 FPGA 120 MHz 时序与控制集收敛要求，`npu_axil_reg_if.sv` 实施了两项结构瘦身：

1. **三级复位触发器划分**：仅将规模很小的状态机、AXI-Lite 通道握手标志、中断使能与启动脉冲置于异步低有效复位域；将需要确定初值的非影子读写寄存器（例如 `cfg_zo_seed_int`、`cmd_base_addr_q`、`cmd_count_q`、`cfg_fuse_ctrl_q` 与 `cfg_shared_scratch_banks`）置于同步复位域；将纯数据、地址、几何参数寄存器以及 AXI-Lite 通道数据锁存器（`aw_idx_q`、`wdata_q`、`wstrb_q`、`rdata_q`）声明为无复位触发器，以削减全局复位高扇出网络并降低切片控制集分裂。
2. **FPGA 64×32 位按字节切分分布式影子读回**：在非 `ASIC_SYNTHESIS` 构建中，模块将 49 个读写配置寄存器的读回路径折叠至四组按字节独立的 64×8 位分布式影子数组（`shadow_ram_b0` 至 `shadow_ram_b3`，配合 64 位已写标志 `shadow_written_q`），通过槽位重映射将偏移 `0x50`–`0x52` 与 `0x48` 折叠至槽 `0x00`–`0x03`，将 `0x57`–`0x5b` 折叠至槽 `0x28`–`0x2b` 与 `0x2f`。AXI-Lite 写地址握手拍（`aw_accept`）即提前完成影子槽命中与索引预译码（`aw_shadow_hit_q`、`aw_shadow_idx_q`），消除原本宽达数十选一的大规模寄存器读回多路树。

### AXI-Lite 事务与时序示例

写地址与写数据分别在各自 `valid && ready` 拍缓存，二者均已就绪且无待接收写响应时提交写入；响应保持至 `bvalid && bready`。读地址在 `arvalid && arready` 拍采样，读数据与 `rvalid` 随后保持至 `rvalid && rready`。内部命令流提取器写入端口 `i_cmd_wr_valid` 仅在计算主体空闲期间由 `npu_cmd_fetcher` 驱动，按 7 位字索引直接写入目标配置寄存器。

以下两幅图取自同一完整时序图，分别展示时刻 0 至 6 与 5 至 12 的任务启动与完成交互：

![AXI-Lite 启动时序](figures/axi_top/axil-start-completion-early.png)

![AXI-Lite 完成时序](figures/axi_top/axil-start-completion-late.png)

[完整时序图](figures/axi_top/axil-start-completion.png) · [可编辑 WaveJSON](figures/axi_top/axil-start-completion.json5) · [SVG](figures/axi_top/axil-start-completion.svg) · [离线编辑页面](figures/axi_top/axil-start-completion.html)

图中每格表示一个 `clk` 周期。写地址与写数据分别在时刻 2 与 3 接收，时刻 4 提交写入并输出 `calc_start`、`npu_busy` 与 `s_axil_bvalid`；时刻 7 完成写响应握手；时刻 10 收到计算主体完成握手，随后清除 `npu_busy` 并置位 `done_sticky`。

![AXI-Lite 读取时序](figures/axi_top/axil-read.png)

[可编辑 WaveJSON](figures/axi_top/axil-read.json5) · [SVG](figures/axi_top/axil-read.svg) · [离线编辑页面](figures/axi_top/axil-read.html)

读地址在时刻 2 接收，寄存的 `s_axil_rvalid` 与 `s_axil_rdata` 随后有效并保持至时刻 5 完成握手。

`CTRL` 位 0 写 1 且最低字节使能有效、计算主体准备好且模块空闲时启动任务；执行期间除 `STATUS` 与 `REG_CMD_STATUS` 清除操作外的非法写入返回 `SLVERR`。`STATUS` 位 2 与 `REG_CMD_STATUS` 位 2 均支持写 1 清零完成标志。当命令流处于忙状态时，单层完成中断自动抑制，仅在整条命令流执行结束或出错时经由 `irq` 统一上报处理器。

### 寄存器字节偏移总表

| 字节偏移 | 寄存器名称与字段说明 |
| --- | --- |
| `0x000`, `0x004`, `0x008` | `REG_CTRL`（位 0 启动，位 `[10:1]` 依次为 16 位输入、逐通道量化、数据流、中断使能、16×8 格式、卷积、缓存旁路、向量、左分块布局、右分块布局）、`REG_STATUS`（位 0 就绪、位 1 忙、位 2 写 1 清零完成标志、位 `[4:3]` 错误码、位 5 恒为 1）、`REG_LAST_ERR`。 |
| `0x010`–`0x01c` | `lhs_base`、`rhs_base`、`dst_base`、`bias_base`。 |
| `0x020`–`0x034` | `k`、`n`、`m` 及左、右、输出行/列字节步长。 |
| `0x038`–`0x050` | `lhs_zp`、`rhs_zp`、`dst_zp`、量化乘数 `q_mult_pt`、量化移位 `q_shift_pt`、激活裁剪下限 `act_min` 与上限 `act_max`。 |
| `0x054`–`0x06c` | 输入与权重复用数、数据流、行列分组数及尾组尺寸。 |
| `0x070` | 配置 ABI 版本，读出 2。 |
| `0x074`–`0x098` | 卷积输入基地址、高宽尺寸、通道数、分组偏移、卷积核尺寸、输出尺寸、步长、扩张、填充与输入偏移。 |
| `0x09c`–`0x0ac` | 卷积能力字段及保留统计字。 |
| `0x0b0`–`0x0e0` | 向量操作编码、长度、能力、保留统计、池化限制、加法量化参数（含 `0x0cc` 第一输入乘数与 `0x0d4` 第二输入乘数）及 Softmax 限制。 |
| `0x0e4`–`0x0f4` | 矩阵能力、部分和行数、输出存储体数量、DMA 最大字节数及 AXI4 数据宽度。 |
| `0x0fc` | 硬件标识常量 `0x4e505531`（ASCII `NPU1`）。 |
| `0x100`–`0x110` | 共享存储总字节数、单存储体字节数、输入激活分配存储体数 `REG_SHARED_IA_BANKS`、合法掩码及部分和目录行数。 |
| `0x114` | `REG_VECTOR_S16_STATUS`（只读）：返回 `s16_status_capture` 捕获的 5 位 16 位空间任务状态。 |
| `0x118`, `0x11c` | `REG_SHARED_SCRATCH_BANKS`（读写，默认 6 个存储体）与 `REG_SHARED_SCRATCH_BYTES`（只读，默认 `0x0000_C000` 即 48 KiB）。 |
| `0x120`–`0x13c` | 部分和控制 `REG_PS_CONTROL`、能力字、保留统计、部分和池、输入缓存与卷积窗口缓存容量。 |
| `0x140`–`0x14c` | 零阶优化控制 `REG_ZO_CTRL`、扰动步长 `REG_ZO_EPS`、伪随机种子 `REG_ZO_SEED`（写入触发单拍加载脉冲）与状态寄存器。 |
| `0x150` | `REG_CMD_BASE_ADDR`（读写）：64 位硬件命令流在主存储器中的起始地址，必须按 8 字节对齐。 |
| `0x154` | `REG_CMD_CTRL`（读写）：位 `[31:16]` 为命令总条数 `cmd_count`，位 1 为命令流完成中断使能，位 0 写 1 触发启动脉冲。 |
| `0x158` | `REG_CMD_STATUS`（读/写 1 清零）：位 `[31:16]` 为剩余未执行命令数 `exec_rem_q`，位 `[4:3]` 为错误码，位 2 写 1 清零完成标志，位 1 为忙标志，位 0 为空闲就绪标志。 |
| `0x15c`–`0x16c` | F1-A 写回残差融合配置：`REG_FUSE_CTRL`（`0x15c`）、`REG_FUSE_RHS_BASE`（`0x160`）、`REG_FUSE_ZP`（`0x164`）、`REG_FUSE_OUT_MULT`（`0x168`）、`REG_FUSE_OUT_SHIFT`（`0x16c`）。 |

## `npu_cmd_fetcher`

`rtl/axi_top/npu_cmd_fetcher.sv` 实现面向多层连续推理的 64 位硬件命令流提取器。模块内部设置 64 深度 × 64 位预取缓冲区（`FIFO_AW = 6`、`FIFO_DEPTH = 64`、`logic [63:0] fifo_mem [0:63]`），采用同步写入、异步单拍读出的访问语义，未附加任何强制存储综合属性，综合器据此自动映射为分布式 LUTRAM（0 BRAM）。

![硬件命令流提取器 64 深度分布式 RAM 预取 FIFO 与零气泡发射架构](../figures/cmd_fetcher_64deep_fifo.png)

可编辑图源：[cmd_fetcher_64deep_fifo.drawio](../figures/cmd_fetcher_64deep_fifo.drawio)。

| 端口分组 | 端口名称 | 方向与宽度 | 功能 |
| --- | --- | --- | --- |
| 控制与状态 | `i_start_pulse`、`i_base_addr[31:0]`、`i_cmd_count[15:0]` | 输入 | 来自 `npu_axil_reg_if` 的命令流基址、总条数与启动脉冲。 |
| 状态反馈 | `o_busy`、`o_done_pulse`、`o_err_code[1:0]`、`o_cmd_rem[15:0]` | 输出 | 反馈忙状态、完成脉冲、错误码与剩余未执行命令条数 `exec_rem_q`。 |
| 计算主体同步 | `i_npu_busy`、`i_npu_sa_ready`、`i_npu_err_code[1:0]`、`i_axi_idle`、`i_start_pending` | 输入 | 共同决定 `npu_ready_for_fetch`，确保在计算主体与总线均空闲时接管只读通道。 |
| 内部写端口 | `o_reg_wr_valid`、`o_reg_wr_idx[6:0]`、`o_reg_wr_data[31:0]` | 输出 | 单拍向 `npu_axil_reg_if` 写入 32 位寄存器值。 |
| AXI4 只读通道 | `o_axi_active`、`m_axi_ar*`、`m_axi_r*` | 输出/输入 | 仅在 `ST_AR_REQ` 与 `ST_R_DATA` 阶段置高 `o_axi_active` 复用顶层只读总线。 |

### 批量突发预取与零气泡层间发射时序

单次批量突发长度 `eff_burst_cmds` 由剩余待取命令数 `fetch_rem_q`、4 KiB 边界余量 `max_4kb_cmds` 与总线单次上限 `MAX_BURST_CMDS`（64 位总线为 64 条，32 位总线为 32 条）取最小值决定。`BURST_NEXT`（操作码 `2'b11`）在批量预取模式下作为单拍空操作跳过，保证与历史命令流兼容。下图展示 64 位 AXI4 总线下单次批量突发内直通发射第 1 层、同步预取第 2 层进入 FIFO，以及第 1 层完成后在 `ST_EXEC` 零气泡发射第 2 层的逐拍波形：

![npu_cmd_fetcher 批量突发预取与 ST_EXEC 零气泡发射时序](figures/axi_top/cmd-fetcher-prefetch.png)

[可编辑 WaveJSON](figures/axi_top/cmd-fetcher-prefetch.json5) · [SVG](figures/axi_top/cmd-fetcher-prefetch.svg)

以基地址 `0x0004_0000`、总计 80 条命令的双层推理为例：拍 1 收到 `i_start_pulse` 后锁存 `cur_addr_q = 0x0004_0000`、`fetch_rem_q = 80`、`exec_rem_q = 80`；拍 3 在 `ST_AR_PREP` 计算首次批量突发 64 条（`arlen = 63`，512 字节）并在拍 4 发布 `m_axi_arvalid`；拍 5 至 7 读回第 1 层寄存器配置经 `r_exec_ok` 直通写入 `npu_axil_reg_if`，其中拍 7 写入 `REG_CTRL (0x000) = 0x0000_0045` 启动第 1 层并置位 `wait_npu_after_burst_q`；拍 8 至 9 同突发内紧随的第 2 层命令经 `r_push_fifo` 写入 `fifo_mem`（`fifo_empty` 拉低），末拍 `m_axi_rlast` 后在拍 10 转入 `ST_WAIT_NPU`；第 1 层在拍 11 释放 `i_npu_busy` 后，提取器无需重新发起 AXI4 读地址请求，直接进入 `ST_EXEC` 在拍 11 至 12 零气泡发射第 2 层配置并启动计算。

## `npu_local_sram_router` 与本地 SRAM 快速通路

`rtl/axi_top/npu_local_sram_router.sv` 位于合并后的 64 位内部 AXI4 主接口与外部 AXI4 总线之间，负责拦截命中 `[0xF000_0000, 0xF000_0000 + i_local_sram_bytes)` 窗口的读写事务，并将其桥接至 `npu_top` 的 128 位片上共享暂存区端口。与此同时，`npu_top` 内部还集成了供 `conv_im2col_frontend` 旁路 AXI4 总线的 128 位直读快速通路，二者通过严格优先仲裁共享片上暂存区读端口。

![0xF000_0000 本地 SRAM 路由拦截与卷积前端 128 位快速通路架构](../figures/local_sram_fastpath_router.png)

可编辑图源：[local_sram_fastpath_router.drawio](../figures/local_sram_fastpath_router.drawio)。

| 机制 | 实现细节 |
| --- | --- |
| 分段地址命中判定 | 寄存 `local_en_q`、`local_full_64k_q`、`local_limit_bytes_q` 与 `local_end_addr_q`。当 `FAST_64K_ALIGNED = 1` 时，高 16 位执行常量比较 `addr[31:16] == 16'hF000`，低 16 位拆分为高 8 位与低 8 位独立判界，降低组合延迟。 |
| 8 深度保序队列 | 内置 `WR_Q_DEPTH = 8` 写保序队列与 `RD_Q_DEPTH = 8` 读保序队列，切断 `aw_fire -> W` 与 `ar_fire -> o_sp_rd_*` 组合旁路，所有队列存储数组置于无复位 `always_ff` 块中，并保证片上与片外混合事务的严格顺序。 |
| 64 位至 128 位宽窄桥接 | 读通道输出 `o_sp_rd_addr = sram_raddr[SRAM_ADDR_W-1:1]`，由 `loc_r_lane_q = sram_raddr[0]` 选出返回 128 位字的高 64 位或低 64 位；写通道输出 `o_sp_wr_data = {s_axi_wdata, s_axi_wdata}`，按 `wr_w_beat_addr[0]` 生成 `{s_axi_wstrb, 8'h00}` 或 `{8'h00, s_axi_wstrb}` 作为 16 位字节写掩码。 |
| 卷积前端 128 位快速通路仲裁 | `npu_top` 执行外部路由器优先的严格仲裁：`fe_sp_fast_rd_gnt = !i_sp_rd_en`，`sp_rd_addr_eff = i_sp_rd_en ? i_sp_rd_addr : fe_sp_fast_rd_addr`。通过 `sp_ext_r1_q <= i_sp_rd_en` 与保持寄存器 `sp_ext_hold_q` 锁存外部读返回数据，避免次拍卷积前端直读覆盖 `o_sp_rd_data`。 |

下图展示默认 48 KiB 片上共享暂存区窗口 `[0xF000_0000, 0xF000_C000)` 下，卷积前端连续 128 位直读 `0xF000_1000`（字地址 `0x100`）、`0xF000_1010`（字地址 `0x101`）期间，在拍 3 与外部路由器读请求 `0xF000_2008`（字地址 `0x200`）发生同拍冲突时的仲裁与数据保持波形：

![0xF000_0000 卷积前端 128 位快速通路与外部路由严格优先仲裁时序](figures/axi_top/local-sram-fastpath.png)

[可编辑 WaveJSON](figures/axi_top/local-sram-fastpath.json5) · [SVG](figures/axi_top/local-sram-fastpath.svg)

在拍 3 中，`i_sp_rd_en` 拉高请求字地址 `0x200`，仲裁器立即将 `fe_sp_fast_rd_gnt` 拉低 1 拍并把 `sp_rd_addr_eff` 切向 `0x200`；拍 4 时共享 SRAM 输出 `D200`，同时 `sp_ext_r1_q` 为高，将 `D200` 经 `o_sp_rd_data` 送往路由器并锁存至 `sp_ext_hold_q`；同一拍卷积前端恢复授权（`fe_sp_fast_rd_gnt = 1`）重发字地址 `0x101`，拍 5 取得 `D101` 时外部路由器的 `o_sp_rd_data` 仍稳定保持 `D200`。

## `npu_axil_top` 与折叠式 `s16_status_capture`

`rtl/axi_top/npu_axil_top.sv` 负责整合寄存器接口、命令流提取器、片上共享暂存区（Scratchpad）路由器、16 位空间状态捕获与计算主体 `npu_top`，对外暴露共同 AXI-Lite 接口、64 位（或 32 位）AXI4 主接口、中断信号 `irq`、忙标志 `npu_busy`，以及内建自测试使能 `i_lbist_en` 与零阶优化伪随机序列状态观测端口 `o_zo_lfsr_state`。

AXI4 主接口信号如下（地址宽度为 `AXI_ADDR_WIDTH`，数据宽度为 `BUS_WIDTH`）：

| 信号 | 方向及宽度 | 功能 |
| --- | --- | --- |
| `m_axi_arvalid` | 输出，1 | 读地址有效。 |
| `m_axi_arready` | 输入，1 | 读地址接收许可。 |
| `m_axi_araddr` | 输出，`AXI_ADDR_WIDTH` | 读地址。 |
| `m_axi_arcache` | 输出，4 | 读事务缓存属性，固定为 `4'b0011`。 |
| `m_axi_arprot` | 输出，3 | 读访问保护属性，固定为 `3'b000`。 |
| `m_axi_arlock` | 输出，2 | 读事务锁定属性，`npu_busy` 有效时为 `2'b01`。 |
| `m_axi_arburst` | 输出，2 | 读突发地址模式。 |
| `m_axi_arlen` | 输出，8 | 读突发拍数减一。 |
| `m_axi_arsize` | 输出，3 | 每次读传输字节数的以二为底对数。 |
| `m_axi_awvalid` | 输出，1 | 写地址有效。 |
| `m_axi_awready` | 输入，1 | 写地址接收许可。 |
| `m_axi_awaddr` | 输出，`AXI_ADDR_WIDTH` | 写地址。 |
| `m_axi_awcache` | 输出，4 | 写事务缓存属性，固定为 `4'b0011`。 |
| `m_axi_awprot` | 输出，3 | 写访问保护属性，固定为 `3'b000`。 |
| `m_axi_awlock` | 输出，2 | 写事务锁定属性，`npu_busy` 有效时为 `2'b01`。 |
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
| `irq` | 输出，1 | 任务或命令流完成中断请求。 |
| `npu_busy` | 输出，1 | 计算主体或命令流提取器正在执行任务。 |
| `i_lbist_en` | 输入，1 | 逻辑内建自测试时钟常开使能，拉高时强制维持 `npu_core_clk` 开启。 |
| `o_zo_lfsr_state` | 输出，32 | 零阶优化片上线性反馈移位寄存器当前状态观测输出。 |

`npu_axil_top.sv` 内部实现三项顶层协调逻辑：

1. **只读通道互斥复用**：由 `cmd_axi_active` 控制内部只读通道多路器，在 `npu_cmd_fetcher` 拉取命令流期间将 `cmd_m_axi_ar*`/`r*` 接入 `npu_local_sram_router`，其余时间接入 `npu_top` 的 `core_m_axi_ar*`/`r*`。
2. **门控时钟 `BUFGCE` 与安全关断**：在常开时钟 `clk` 域生成时钟使能 `npu_clk_gate_en`，覆盖任务启动挂起、计算主体忙、命令流只读活动、零阶优化种子加载脉冲 `zo_seed_load_pulse_reg` 以及 `i_lbist_en`。进入关断前必须确认计算主体就绪、在途 AXI 事务排空且片上暂存区读写均空闲（`!sp_sram_rd_en && !sp_sram_wr_en`），确保暂存区末拍读写不丢失。
3. **折叠式 `s16_status_capture`**：该模块归并定义在 `npu_axil_top.sv` 末尾，监控 16 位空间任务期间 DMA、AXI4 通道与桥接排空信号，生成 5 位状态向量送回 `npu_axil_reg_if` 的 `0x114` 寄存器。

## `axil_top_with_ram`

`rtl/axi_top/axil_top_with_ram.sv` 面向独立模块仿真与回归测试，直接将 `npu_axil_top` 的 AXI4 主接口与 `soc_axi_ram` 连接。除共同 AXI-Lite 接口外，对外暴露下列端口：

| 信号 | 方向 | 宽度 | 功能 |
| --- | --- | ---: | --- |
| `irq` | 输出 | 1 | NPU 完成中断请求。 |
| `mem_reload_req` | 输入 | 1 | 传给 `soc_axi_ram` 的仿真存储初始化数据重载请求。 |
| `npu_busy` | 输出 | 1 | NPU 正在执行任务。 |

主存储器深度按 `MEM_DP * 32 / BUS_WIDTH` 计算，`MEM_PATH`、`MEM_WORD_WIDTH` 与 `MEM_INIT_EN` 控制仿真镜像初始化。其余参数配置计算规模、窗口缓存、向量引擎、DMA 与时钟门控，AXI-Lite 访问与命令流启动时序与 `npu_axil_top` 完全一致。
