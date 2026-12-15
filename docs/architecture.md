# 硬件架构

## SoC 组成与统一计算路径

`soc_top` 集成 PicoRV32 处理器、NPU、AXI4 互连、主存储器与通用异步收发器。处理器通过固定 32 位数据宽度、16 位地址宽度的 AXI-Lite 从接口配置任务；NPU 通过 AXI4 主接口访问片外主存储器与片上共享暂存区（Scratchpad）。顶层参数 `NPU_AXI_DATA_WIDTH` 用于选择 AXI4 总线的 32 位或 64 位数据宽度，默认配置为 64 位，并同步应用于 SoC 数据互连与主存储器接口；处理器指令总线与寄存器配置数据宽度保持 32 位。寄存器地址映射与软件访问方式见 [寄存器说明](../drivers/registers_v2.md) 与 [驱动说明](../drivers/README.md)。

`rtl/axi_top/npu_axil_top.sv` 在寄存器接口与计算主体之间集成五个子模块：负责配置译码、影子读回与中断管理的 `npu_axil_reg_if`、负责批量预取 64 位寄存器配置流的 `npu_cmd_fetcher`、负责片上共享暂存区地址拦截与宽窄桥接的 `npu_local_sram_router`、折叠在顶层源文件中的 16 位空间任务状态捕获单元 `s16_status_capture`，以及包含全部计算与缓冲资源的 `npu_top`。系统整体互连与存储分区结构如下图所示（可编辑源文件位于 `figures/unified_64k_npu_arch.drawio`）。

![统一 64 KiB 三路共享 SRAM 与命令流提取器架构](figures/unified_64k_npu_arch.png)

`rtl/npu/top/npu_top.sv` 使用统一的矩阵控制器、输入激活（IA）加载器、权重（Weight）加载器、计算阵列、重量化单元与输出写回单元。普通卷积的滑动窗口展开请求由加载器提交给 DMA，且针对命中片上共享暂存区地址窗口的特征图读取提供了旁路 AXI4 总线的 128 位本地 SRAM 快速通路；全连接层与可直接映射为通用矩阵乘法的逐点卷积直接提交矩阵分块请求。构建参数 `PCR_ENGINE=1` 启用可寻址部分和帧存储与容量调度，中间部分和保持完整 INT32 精度。计算阵列、卷积展开、16 位激活、逐通道量化以及权重驻留模式与输入驻留模式均由同一套顶层参数控制。

VCE 与矩阵路径共享 DMA 窗口缓存，支持深度可分离卷积、平均池化、最大池化、最小池化、量化加法、Softmax 与基础向量运算。参数 `VECTOR_PE_COUNT` 默认取 `min(SIZE, 16)`，16×16 阵列配置对应 16 个向量处理单元。深度可分离卷积的乘加运算、参数读取、量化请求与输出写回并行推进；结果缓冲保存量化返回标签与有效通道数，使下一通道组的权重加载能够与上一组的结果写回重叠执行。

矩阵路径与 VCE 共用同一条主动拉取式窄流水重量化引擎。`npu_top.sv` 将 `REQUANT_COMPUTE_LANES` 定义为 `(SIZE >= 4 && (SIZE % 4) == 0) ? 4 : SIZE`，在 16×16 阵列配置下固定使用 4 个并行量化计算通道，与共享部分和 SRAM 的 128 位单存储体读位宽（4 个 INT32 元素）对齐，从而将计算阵列尺寸与重量化并行度解耦。该 4 通道流水线具有 7 级固定延迟（`REQUANT_LATENCY = 7`），由通用矩阵乘法、深度可分离卷积、写回残差融合单元以及向量加法单元按任务阶段时分复用；在通道 0 上同时支持 16 位标量宽模式量化与 VCE 标量旁路运算。

普通卷积与深度可分离卷积的原始输入图像读取经过双路组相联窗口缓存。默认数据容量为 4 KiB，缓存行长度为 128 字节，对应 16 个缓存组；`IM2COL_CACHE_BYTES` 控制缓存数据容量（512 字节至 65536 字节的 2 的幂），`CONV_CACHE_SETS` 按容量、路数与行长自动计算。具体配置与实测结果见 [深度可分离卷积共享量化与性能比较](dw_shared_quant_20261121.md)，向量执行结构见 [VCE 说明](vector_engine.md)。本仓库围绕系统级吞吐与片上访存效率实施的三项专项架构优化分别记录于 [算子融合优化](opt_operator_fusion.md)、[源与目的地址安全重叠与统一共享静态随机存取存储器](opt_src_dst_overlap.md) 与 [硬件命令流提取与离线编译器](opt_cmd_stream_compiler.md)。

## 硬件命令流提取器与 64 深度预取 FIFO

`rtl/axi_top/npu_cmd_fetcher.sv` 实现 64 位 AXI4 硬件命令流提取器，用于将连续多层的寄存器配置与任务同步从处理器卸载至硬件状态机。该模块位于 `npu_axil_top` 内部，与 `npu_top` 共享同一条 AXI4 只读通道：仅当 `npu_top` 处于空闲状态、主接口无在途读写事务且无待处理启动脉冲时，提取器才置位 `o_axi_active` 接管读通道，从主存储器批量突发预取 64 位命令字，并将译码结果直接送入 `npu_axil_reg_if` 的内部寄存器写端口（`i_cmd_wr_valid`、`i_cmd_wr_idx`、`i_cmd_wr_data`）。

处理器通过三个寄存器控制命令流执行：`REG_CMD_BASE_ADDR`（`0x150`）保存 8 字节对齐的命令流起始地址；`REG_CMD_CTRL`（`0x154`）高 16 位保存命令总条数 `cmd_count`，位 1 控制完成中断使能，位 0 写入 1 产生单拍启动脉冲；`REG_CMD_STATUS`（`0x158`）高 16 位实时反映剩余未执行命令数 `exec_rem_q`，位 4 至位 3 报告错误码（`2'b00` 无错误、`2'b01` 为 NPU 任务错误、`2'b10` 为 AXI4 总线读错误、`2'b11` 为非法配置），位 2 为写 1 清零的完成标志，位 1 为忙标志，位 0 为空闲就绪标志。

为了消除多层连续推理时的层间取指气泡，`npu_cmd_fetcher.sv` 在内部集成了一个 64 深度 × 64 位预取缓冲区（`FIFO_AW = 6`、`FIFO_DEPTH = 64`，数组声明为 `logic [63:0] fifo_mem [0:63]`）。该数组采用同步写、异步单拍读（`fifo_rd_word = fifo_mem[fifo_rd_ptr_q[5:0]]`）的访问模式，且不在源代码中附加强制综合属性，由综合工具按访问语义自然推断为分布式 LUTRAM，不占用块随机存取存储器。架构与双层执行流程如下图所示（可编辑源文件位于 `figures/cmd_fetcher_64deep_fifo.drawio`）。

![硬件命令流提取器 64 深度分布式 RAM 预取 FIFO 与零气泡发射架构](figures/cmd_fetcher_64deep_fifo.png)

每条命令字宽 64 位：高 2 位 `cmd_word[63:62]` 为操作码，`cmd_word[43:32]` 为 12 位寄存器字节偏移（合法范围要求高 3 位 `cmd_offset[11:9]` 全零，以 `cmd_offset[8:2]` 作为 7 位寄存器字索引），低 32 位 `cmd_word[31:0]` 为写入数据。在 64 位 AXI4 总线配置下每拍直接解析一条命令，单次批量突发上限 `MAX_BURST_CMDS = 64` 条（512 字节）；在 32 位总线配置下按先低 32 位、后高 32 位的两拍顺序锁存拼装，单次批量突发上限 `MAX_BURST_CMDS = 32` 条（256 字节）。每次读请求的实际突发命令条数 `eff_burst_cmds` 取剩余待取命令数 `fetch_rem_q`、距离下一个 4 KiB 地址边界的可用命令数 `max_4kb_cmds` 与 `MAX_BURST_CMDS` 三者的最小值。模块支持四种操作码：

| 操作码编码 | 名称 | 硬件执行语义 |
| --- | --- | --- |
| `2'b00` | `WRITE_REG` | 向内部寄存器字索引 `cmd_offset[8:2]` 写入 32 位数据 `cmd_data`；当写入目标为 `REG_CTRL`（字索引 `7'h00`）且 `cmd_data[0]` 为 1 时，置位 `wait_npu_after_burst_q` 与 `check_npu_err_q`，本次突发中尚未发完的后续命令转入 64 深度 FIFO 缓存 |
| `2'b01` | `WAIT_IDLE` | 置位 `wait_npu_after_burst_q` 与 `check_npu_err_q`，等待计算主体空闲、主接口排空且无待处理启动请求；本次突发内随后的命令同样压入 64 深度 FIFO |
| `2'b10` | `END` | 标记命令流正常结束；若当前处于突发读阶段，则停止继续发射并将 `fetch_rem_q` 与 `exec_rem_q` 清零，待突发排空后发布完成脉冲并返回 `ST_IDLE` |
| `2'b11` | `BURST_NEXT` | 在批量预取架构下作为单拍空操作（NOP）直接跳过，以向后兼容旧版离线编译器生成的显式突发分界命令流 |

提取器采用六状态有限状态机（`ST_IDLE`、`ST_WAIT_NPU`、`ST_AR_PREP`、`ST_AR_REQ`、`ST_R_DATA`、`ST_EXEC`）：

1. **启动与合法性校验（`ST_IDLE`）**：启动脉冲到达瞬间若 `i_cmd_count` 为 0 或基地址 `i_base_addr` 未按 8 字节对齐，状态机立即上报 `ERR_BAD_CFG`（`2'b11`）并发布完成脉冲；合法配置则锁存 `cur_addr_q`、`fetch_rem_q` 与 `exec_rem_q` 并进入 `ST_WAIT_NPU`。
2. **批量突发预取与直通执行（`ST_AR_PREP` -> `ST_AR_REQ` -> `ST_R_DATA`）**：当 `npu_ready_for_fetch` 成立且 FIFO 为空时，状态机经 `ST_AR_PREP` 锁存 `burst_cmds_q` 并在 `ST_AR_REQ` 发出单次批量 AXI4 读地址突发。在 `ST_R_DATA` 阶段，当前层命令通过 `r_exec_ok` 直接写入 `npu_axil_reg_if`；一旦遇到 `REG_CTRL[0]=1` 启动写入或 `WAIT_IDLE` 指令，同一 AXI4 突发中剩余的后续层命令经 `r_push_fifo` 依次写入 `fifo_mem`，突发末拍 `m_axi_rlast` 后转入 `ST_WAIT_NPU`。
3. **零气泡层间发射（`ST_WAIT_NPU` -> `ST_EXEC`）**：当上一层计算结束且 `npu_ready_for_fetch` 重新置高时，若 FIFO 非空（`!fifo_empty`），状态机无需发起任何 AXI4 读地址请求，直接进入 `ST_EXEC` 状态，依托 `fifo_mem` 的异步单拍读接口每周期向 `npu_axil_reg_if` 连续发射 1 条命令，实现零气泡层间切换。

**双层连续命令流执行实例**：假设 64 位 AXI4 总线配置下，双层推理共包含 80 条命令，存放于主存储器基地址 `0x0004_0000`（第 1 层占 24 条命令 `#0` 至 `#23`，第 2 层占 56 条命令 `#24` 至 `#79`）。处理器依次写入 `REG_CMD_BASE_ADDR (0x150) = 0x0004_0000` 与 `REG_CMD_CTRL (0x154) = 0x0050_0003`（`cmd_count = 80`，`irq_en = 1`，`start = 1`）。提取器在 `ST_AR_PREP` 计算首次批量突发长度为 `min(80, 512, 64) = 64` 条，向主存储器发出 `araddr = 0x0004_0000`、`arlen = 63`（512 字节）读请求，同时 `fetch_rem_q` 由 80 递减至 16。读数据返回期间，命令 `#0` 至 `#22` 经 `r_exec_ok` 直通写入各配置寄存器；命令 `#23` 写入 `REG_CTRL (0x000) = 0x0000_0045`（`start = 1`，卷积与权重驻留使能），立刻启动第 1 层卷积并置位 `wait_npu_after_burst_q`。同一突发中紧随其后的命令 `#24` 至 `#63`（共 40 条）经 `r_push_fifo` 写入 `fifo_mem[0..39]`，末拍完成后提取器在 `ST_WAIT_NPU` 等待第 1 层完成。第 1 层结束的下一拍，提取器立即由 `ST_WAIT_NPU` 进入 `ST_EXEC`，在 40 个连续周期内零气泡发射命令 `#24` 至 `#63`；FIFO 读空后再发起第二次批量突发 `araddr = 0x0004_0200`、`arlen = 15`（128 字节），取回剩余 16 条命令完成第 2 层启动与收尾。配套离线编译与命令流打包流程见 [硬件命令流提取与离线编译器](opt_cmd_stream_compiler.md)。

## 统一三路共享 SRAM 与 0xF000_0000 本地 SRAM 快速通路

片上数据存储由 `SHARED_BANK_COUNT` 个（6 至 9 个）容量为 `SHARED_BANK_BYTES` 字节（2048、4096 或 8192 字节）的 128 位宽、同步单读单写物理存储体构成，总容量为两者乘积。通用与 ASIC 构建配置 [`config/npu.mk`](../config/npu.mk) 默认采用 9 个 2 KiB 存储体（总容量 18 KiB）；FPGA 基础配置 [`config/npu_fpga.mk`](../config/npu_fpga.mk) 默认采用 7 个 8 KiB 存储体（总容量 56 KiB）；启用片上跨层暂存区的 64 KiB 统一配置采用 8 个 8 KiB 存储体（总容量 64 KiB）。内部 128 位存储接口独立于外部 AXI4 总线宽度。

ASIC 实现使用完整的 `RAMTP128X16` 数据容量，2 KiB、4 KiB 与 8 KiB 存储体分别由 8 个、16 个与 32 个存储宏单元组成。FPGA 实现要求 8 KiB 存储体，每个存储体映射为 2 个 `RAMB36E1` 原语，全部数据位均可寻址，校验位单独统计。物理映射关系与实测范围见 [共享 RAM 映射](shared_ram_mapping.md)。

在 `ia_ps_channel_ram`（FPGA 固定 4 通道模式，默认 `p_fixed_ps_channels=1`）与 `ia_ps_shared_ram`（ASIC 轮转通道模式，`p_fixed_ps_channels=0`）中，同一套物理存储体池在任务配置阶段按存储体粒度严格互斥划分为输入激活、部分和（PS）与跨层片上共享暂存区三路分区，不额外例化独立的跨层暂存 SRAM 阵列：

1. **输入激活分区**：物理存储体 `0` 恒归输入激活专用；当软件通过 `REG_SHARED_IA_BANKS`（`0x108`）配置 1 个、2 个或 4 个输入激活存储体时，物理存储体 `0` 至 `ia_layout_banks - 1` 按低位交织分配给输入激活加载器。存储完整 16 位输入激活流式行时，每行同时读取两个存储体，因此至少需要分配 2 个输入激活存储体。
2. **部分和分区**：物理存储体 `ia_layout_banks` 至 `p_banks - 1 - scratch_banks` 分配给部分和缓冲与输出环形桥接器。FPGA 固定 4 通道模式至少保留 1 个部分和存储体（`SHARED_MIN_PS_BANKS = 1`），ASIC 轮转模式至少保留 4 个部分和存储体（`SHARED_MIN_PS_BANKS = 4`）。
3. **跨层暂存区分区**：顶部物理存储体 `p_banks - scratch_banks` 至 `p_banks - 1` 采用自顶向下倒序映射分配给跨层暂存区（逻辑相对存储体 0 对应物理存储体 `p_banks - 1`，逻辑相对存储体 1 对应物理存储体 `p_banks - 2`，依此类推）。该分区在层间切换时保持数据驻留，不随任务配置清除。

软件通过 `REG_SHARED_SCRATCH_BANKS`（`0x118`，可读可写）动态调整跨层暂存区占用的顶部物理存储体数量，并通过只读寄存器 `REG_SHARED_SCRATCH_BYTES`（`0x11c`）查询当前生效的暂存区字节容量。在 8 个 8 KiB 存储体配置下，复位默认分配 6 个存储体（48 KiB）给跨层暂存区（地址窗口 `[0xF000_0000, 0xF000_C000)`），保留 1 个存储体（8 KiB）给输入激活与 1 个存储体（8 KiB）给部分和；软件可在 `0` 至 `SHARED_PHYSICAL_BANKS - 1 - SHARED_MIN_PS_BANKS` 范围内按层重配。当 `REG_SHARED_SCRATCH_BANKS` 写为 0 时，地址拦截关闭，全部 64 KiB 存储体均归输入激活与部分和共用。

为了同时兼顾 AXI4 总线兼容性与卷积特征图读取带宽，片上暂存区访问由 `npu_local_sram_router`（外部 AXI4 64b/128b 拦截路由）与 `npu_top` 内部 128 位本地 SRAM 快速通路双路径协同实现，其互连、仲裁与地址实例如下图所示（可编辑源文件位于 `figures/local_sram_fastpath_router.drawio`）。

![0xF000_0000 本地 SRAM 路由拦截与卷积前端 128 位快速通路架构](figures/local_sram_fastpath_router.png)

1. **`npu_local_sram_router` 64 位 AXI4 拦截与保序桥接**：模块挂接于合并后的内部 AXI4 主接口与外部 AXI4 总线之间，寄存有效窗口上下界（`local_en_q`、`local_full_64k_q`、`local_limit_bytes_q`、`local_end_addr_q`）。在默认的 64 KiB 对齐快速路径下（`FAST_64K_ALIGNED = 1`），地址命中判定拆分为高 16 位常量匹配（`addr[31:16] == 16'hF000`）与低 16 位高/低 8 位分段界限比较，将关键路径逻辑级数压至最低。模块内置深度为 8 的写保序队列（`WR_Q_DEPTH = 8`）与深度为 8 的读保序队列（`RD_Q_DEPTH = 8`），并切断 `aw_fire -> W` 与 `ar_fire -> o_sp_rd_*` 组合旁路，所有存储阵列置于无复位时序块中。命中暂存区窗口的读事务经 1 拍同步读返回并按字内偏移位 `loc_r_lane_q`（即 `sram_raddr[0]`）选择高 64 位或低 64 位数据；写事务将 64 位写数据复制至 128 位总线并按 `wr_w_beat_addr[0]` 将 8 位字节写掩码移位至高字节段或低字节段，实现零等待写入；未命中本地窗口的事务零气泡直通外部 AXI4 总线 `m_ext_axi_*`。
2. **`npu_top` 卷积前端 128 位本地 SRAM 快速通路与严格优先仲裁**：当 `conv_im2col_frontend` 发起的特征图读取地址落入 `[0xF000_0000, 0xF000_0000 + fe_sp_fast_bytes)` 时（其中 `fe_sp_fast_bytes = cfg_shared_scratch_banks << SP_BANK_SHIFT`），请求直接通过 `fe_sp_fast_rd_en` / `fe_sp_fast_rd_addr` 经 `axi_dual_block_dma` 与 `axi_block_dma_arbiter` 透传至 `npu_top`，完全旁路 AXI4 读通道仲裁与 64 位拆拍，单周期读取 128 位（16 字节）特征图数据。由于 `ia_ps_channel_ram` 的暂存区物理读端口仅有一路，`npu_top` 对外部路由器读端口 `i_sp_rd_en` 与卷积前端快速通路 `fe_sp_fast_rd_en` 执行严格优先仲裁：`fe_sp_fast_rd_gnt = !i_sp_rd_en`，有效读地址 `sp_rd_addr_eff = i_sp_rd_en ? i_sp_rd_addr : fe_sp_fast_rd_addr`。为防止外部路由器读取结果的次拍被卷积前端紧随的快速通路读数据覆盖，`npu_top` 设置 1 拍追踪寄存器 `sp_ext_r1_q <= i_sp_rd_en` 与 128 位保持寄存器 `sp_ext_hold_q`：当 `sp_ext_r1_q` 为高时锁存 `u_ram_sp_rd_data` 并直通输出 `o_sp_rd_data`，其余周期保持 `sp_ext_hold_q`。

**地址窗口与并发仲裁实例（默认 48 KiB 暂存区窗口 `[0xF000_0000, 0xF000_C000)`）**：

- **实例 A（卷积前端 128 位直读）**：卷积展开前端读取位于 `0xF000_1000` 的片上输入特征图，地址高 16 位为 `16'hF000` 且低 16 位 `0x1000 < 0xC000`，命中快速通路。前端计算 128 位字地址 `0x1000 >> 4 = 16'h0100`，在不占用外部 AXI4 读通道且无 64 位拆拍等待的条件下，1 拍后从共享存储体取回 16 字节连续像素。
- **实例 B（外部路由与卷积前端同拍冲突）**：假设某时钟周期内，向量引擎或矩阵读取通过 `npu_local_sram_router` 访问 `0xF000_2008`（128 位字地址 `0x2008 >> 4 = 16'h0200`，`loc_r_lane_q = 1` 取高 64 位），同一周期卷积前端请求快速通路地址 `16'h0101`。仲裁器优先授权外部路由器（`i_sp_rd_en = 1`，`fe_sp_fast_rd_gnt = 0`），该拍向共享 SRAM 送出地址 `0x0200`；次拍 `sp_ext_r1_q` 置高，将返回的 128 位数据 `D200` 输出给路由器并锁存至 `sp_ext_hold_q`，同时卷积前端重新获得授权（`fe_sp_fast_rd_gnt = 1`）并读取 `0x0101`，两路数据互不覆盖。
- **实例 C（64 位片上写与片外权重直通）**：`oa_writer` 向 `0xF000_1000` 发起 64 位写突发，路由器将其映射至 128 位字地址 `0x0100`，因 `wr_w_beat_addr[0] == 0`，输出写掩码 `o_sp_wr_mask = {8'h00, s_axi_wstrb}` 仅更新低 8 字节并零等待返回 `OKAY`；同一任务中权重加载器读取 `0x0002_0000` 处的片外权重时，地址高 16 位不等于 `16'hF000`，请求不进入片上 SRAM，经 `m_ext_axi_*` 零气泡直通外部主存储器。

输入激活、部分和与跨层暂存区各自拥有独立的请求与返回端口，存储体级静态互斥保证三者在同一任务周期内不产生物理端口争用。输入激活的紧凑 INT8 行使用 1 个 128 位读端口，INT16 行使用 2 个不同存储体的读端口。部分和的一行包含 16 个 INT32 值，占用 4 个 128 位字，在 4 个通道上并行读写。每个物理存储体每周期最多接受 1 次读与 1 次写；同地址同时读写、重复端口访问、越界地址及非法分配均触发容量错误。

下表给出 7 个 2 KiB 存储体配置的输入激活与部分和分配示例（跨层暂存区为 0 个存储体）：

| 输入激活存储体数 | 输入激活容量 | 部分和容量 | 紧凑 INT8 输入激活的 R 上限 | INT16 输入激活的 R 上限 |
| --- | --- | --- | --- | --- |
| 1 | 2 KiB | 12 KiB | 4 | 不支持 |
| 2 | 4 KiB | 10 KiB | 8 | 4 |

下表给出 8 个 8 KiB 存储体（64 KiB 统一共享池）在 FPGA 固定 4 通道模式下的典型三路分配组合：

| 跨层暂存区存储体数 | 输入激活存储体数 | 部分和存储体数 | 跨层暂存区容量 | 输入激活容量 | 部分和容量 |
| --- | --- | --- | --- | --- | --- |
| 6（复位默认） | 1 | 1 | 48 KiB | 8 KiB | 8 KiB |
| 4 | 2 | 2 | 32 KiB | 16 KiB | 16 KiB |
| 0 | 2 | 6 | 0 KiB | 16 KiB | 48 KiB |
| 0 | 4 | 4 | 0 KiB | 32 KiB | 32 KiB |

表中 `R` 表示每组流式操作数的分块数，紧凑 INT8 双缓冲需要 `512R` 字节，INT16 双缓冲需要 `1024R` 字节。对于任意合法配置，输入激活字节数为 `IA_BANKS × SHARED_BANK_BYTES`，跨层暂存区字节数为 `SCRATCH_BANKS × SHARED_BANK_BYTES`，部分和字节数为 `(SHARED_BANK_COUNT - IA_BANKS - SCRATCH_BANKS) × SHARED_BANK_BYTES`。物理容量通过 `REG_SHARED_TOTAL_BYTES`（`0x100`）、`REG_SHARED_BANK_BYTES`（`0x104`）、`REG_SHARED_IA_BANK_MASK`（`0x10c`）与 `REG_SHARED_SCRATCH_BYTES`（`0x11c`）向软件报告。跨层内存复用方案见 [源与目的地址安全重叠与统一共享静态随机存取存储器](opt_src_dst_overlap.md)。

## 窗口供数与任务完成

`WINDOW_LANES` 在 16 个向量处理单元配置下默认为 16；较小处理单元配置默认采用 `BUS_WIDTH / 8`。窗口缓存的同步读取宽度独立于外部 AXI4 总线宽度，16 路窗口对应 128 位原始数据，单周期可提供 16 个 INT8 元素或 8 个 INT16 元素。原始 INT8 数据经过符号扩展与零点偏移校正后以 16 位元素返回。输入激活紧凑写入与卷积核展开写入可接收完整窗口，非紧凑输入激活写入按总线字节数限制每拍的元素数量。字边界、卷积核位置边界与尾部均由有效掩码控制，加载器只消费有效元素。

共享读仲裁器先保存客户端与矩阵描述符，`axi_dual_block_dma` 再保存前端所需的几何坐标。普通卷积最多保留两条尚未完成的描述符，使下一条描述符的准备与当前分块的执行重叠推进。当前滑动窗口展开分块的末拍返回后即可报告描述符完成，缓存填充与预取继续由 `rd_busy` 与 `conv_busy` 记录；相同图像配置的下一分块可以连续执行。切换到线性读取、新任务配置或报告整个卷积任务完成时，硬件均等待相应物理读取全部结束。

所有普通矩阵与卷积任务使用 `operand_completion_seen` 记录完成接收。`done_valid` 在输出流水线、加载器预取、窗口缓存及可选操作数缓存全部满足空闲条件后发布，握手后保持抑制直至控制器完成状态撤销，确保每项任务只上报一次完成事件。接口协议与排空条件见 [block_dma 矩阵与 im2col 接口](block_dma_im2col.md)。

## 任务配置与范围检查

任务接收后，卷积描述符与权重布局保存在任务上下文中。配置控制器利用多级准备阶段计算权重分配容量、卷积张量长度与地址范围，并在提交计算命令前完成全部合法性检查。

| 配置阶段 | 运算与寄存内容 |
| --- | --- |
| 上下文接收 | 保存矩阵维度；按权重布局选择原始维度或分块数 |
| 第一级准备 | 计算四个 16×16 位权重分积，以及输入、卷积核与输出的二维面积 |
| 第二级准备 | 归并权重交叉分积；计算输入面积及卷积核面积与通道数的分积 |
| 容量阶段 0 | 组合完整权重字节数、输入字节数及归约元素数 |
| 容量阶段 1 | 保存 DMA 分配区间末端，检查地址溢出与卷积维度 |
| 容量阶段 2 | 汇总卷积配置检查结果 |
| 容量阶段 3 至 5 | 检查分块配置，形成任务状态并提交计算命令 |

地址检查分别判断字节数高位与低 32 位相加产生的进位，保留完整的越界判断。部分乘积在独立时钟周期寄存，地址加法与最终配置判断分阶段执行。该流程与共享存储及输出配置并行准备，任务启动的配置周期数保持固定。

## 输入激活紧凑格式与偏置同步读取

在紧凑存储模式下，INT8 流式操作数直接保存在输入激活 SRAM 中，读取时执行符号扩展并加上对应的零点偏移。卷积 DMA 若返回经过校正的 INT16 激活数据，写入输入激活 SRAM 前先减去同一个输入零点偏移以恢复原始 INT8 表示，该过程保留包含填充零值在内的全部数值。INT16 流式操作数则占用完整的 16 位输入激活存储空间。权重驻留模式下输入激活区保存激活张量，输入驻留模式下输入激活区保存 INT8 权重张量，另一加载器负责处理激活数据；普通矩阵布局与按 16×16 分块打包的布局均得到保留。

`bias_loader_buffer` 将两个逻辑存储体保存在统一的 64 位同步 RAM 中，DMA 通过独立写端口加载 INT32 偏置。32 位 AXI4 数据使用字节写使能更新相应半字，64 位 AXI4 数据直接更新整字。权重驻留模式的首个偏置向量在 DMA 加载期间写入向量寄存器；选择驻留窗口内的其他分块时，硬件连续读取元素对，在 `SIZE=16` 配置下共读取 8 个元素对，全部就绪后置位 `bias_valid`。输入驻留模式在 `group_read_start` 边沿保存执行组的存储体与起点，顶层在消费当前结果时提前请求下一行偏置，从而保持每拍提供 1 个偏置的吞吐，且对另一存储体的 DMA 写入能够与连续读取并行推进。

## DiP 脉动计算阵列

`npu_matrix_engine` 围绕 16×16 对角输入传播（DiP）权重驻留脉动阵列（`ws_systolic_array.sv`，共 256 个乘加处理单元）组织矩阵乘与卷积展开计算。矩阵引擎从前端调度、权重对角预加载、输入激活齐发、单个处理单元乘加到右侧跨 K 分块部分和累加与窄流水写回的完整微架构数据流如下图所示（可编辑源文件位于 `figures/systolic_array_dip_dataflow.drawio`）。

![16×16 DiP 脉动阵列与矩阵引擎微架构数据流](figures/systolic_array_dip_dataflow.png)

### 脉动阵列数据流机制

1. **权重驻留预加载与对角重排**：`kernel_loader` 通过 AXI4 块 DMA 读取权重（支持 4 级预取，WS 模式下可选注入零阶优化片上随机扰动 `i_zo_lfsr_z`），经 `kernel_loader_buffer`（2 个逻辑预取槽与 3 个物理存储槽，每列独立 1R1W 同步存储）送入两级 4 选 1 桶形旋转网络 `kernel_column_select4`。旋转网络按 `B[(row + col) mod 16][col]` 规则生成对角序 16 列权重 `weight_in[0..15]`；连续 16 个时钟周期拉高 `store_weight_req`，将权重经 `weight_prefetch` 链自顶向下压入阵列各行，并在末拍触发 `weight_commit` 完成工作权重切换。
2. **输入激活整行齐发与对角环形传递**：`ia_loader` 从 `ia_ps_channel_ram` 的输入激活物理分区双端口读出 128 位数据，紧凑 INT8 模式下完成符号扩展与输入零点校正（`cfg_compact_offset` / `lhs_zp`），每周期单拍齐发 16 列元素 `ia_out[0..15]` 与 `ia_row_valid` 直接送入阵列第 0 行，省去传统脉动阵列所需的 120 级三角偏斜与反偏斜寄存器链。进入阵列后，第 `p` 行、第 `q` 列的处理单元接收上一行右邻列寄存输出 `data_pipe[p - 1][(q + 1) mod 16]`（第 0 列元素 `data_pipe[p - 1][0]` 环形回绕至第 `p` 行第 15 列），使每列按循环归约顺序与驻留权重 `B[(p + q) mod 16][q]` 精确配对，16 列在同一输出周期齐拍流出结果。
3. **处理单元内部乘加与列向传递**：单个处理单元 `ws_systolic_cell.sv` 保留独立综合边界，内部包含 `weight_prefetch`、`weight_active`、`data_reg` 与 32 位输出重定时寄存器 `sum_out_reg`（综合时自然吸收至 FPGA `DSP48E1` 的 `PREG`，消除独立输入部分和触发器）。每拍执行有符号乘加 `mac_result = data_reg * weight_active + sum_in`（支持 INT8×INT8 与 INT16×INT8，累加位宽 32 位），乘加结果经 `sum_out_reg` 沿同列垂直向下传递至 `PE[p + 1, q]`；输入激活经 `data_reg` 锁存后直连 `data_out` 传向下一行左邻列。由于 `sum_out_reg` 重定时于输出端，`ws_systolic_array.sv` 在第 0 行入口为累加初值 `sum_in[0..15]` 插入 1 拍补拍寄存器 `sum_in_d1[0..15]`，使整阵固定流水延迟为 `SIZE + 1 = 17` 拍；`compute_core.sv` 同步维护 17 拍元数据移位链 `row_valid_pipe[16:0]`、`row_final_pipe[16:0]` 与 `row_last_pipe[16:0]`，确保控制标志与底部输出 `systolic_sum[0..15]`（16 × INT32 = 512 位/拍）逐拍对齐。
4. **`ps_frame_store.sv` 多 K-tile 跨块累加**：当归约维度 `K > 16` 时，矩阵引擎沿 K 维拆分为多个 `K = 16` 分块并在 `bias_mux` 与 `ps_frame_store.sv` 之间构成跨块累加回路。首个 K 分块（`frame_init = 1`、`bias_sleep = 0`）由 `bias_mux` 选择 `bias_loader` 锁存的 `compute_bias_in[0..15]` 送入阵列顶行作为累加初值；阵列底部流出的中间部分和（`!frame_final`）经 `ps_buffer` 与 `ps_frame_store.sv` 按 4 通道 128 位并发写入 `ia_ps_channel_ram` 部分和分区，同时在 16 项物理帧槽目录（`frame_lengths`、`frame_valid`）中登记帧长并向控制器输出 `ps_frame_ready` 与 `ps_frame_pressure`。进入后续 K 分块（`!frame_init`、`bias_sleep = 1`）时，`ps_frame_store.sv` 响应 `replay_trigger` 从 4 个部分和通道同步读回 512 位部分和至 4 项解码 FIFO（`DECODE_FIFO_ROWS = 4`），按拍输出 `replay_data[511:0]` 经 `ps_data_out[0..15]` 送回 `bias_mux` 作为下一轮阵列顶行累加初值。执行最后一个 K 分块（`frame_final = 1`）时，部分和旁路帧写回并同步生成原地覆写地址 `acc_inplace_valid` 与 `acc_inplace_addr`，经 `compute_core.sv` 末级输出寄存器（`acc_data_out[0..15]`、`acc_data_valid`）隔离后送入 `ps_result_ring_bridge`。

### 16×16 分块多 K-tile 计算示例（`M = 16, N = 16, K = 64`）

以权重驻留模式下单个输出分块 $C_{16\times 16} = A_{16\times 64} \cdot B_{64\times 16} + \mathrm{bias}_{16}$ 为例，归约维度 $K = 64$ 被 `ps_window_scheduler` 拆分为 4 个连续的 $K = 16$ 分块（记为 $t \in \{0, 1, 2, 3\}$，分别覆盖归约区间 $k \in [0,15], [16,31], [32,47], [48,63]$），在共享帧槽 `frame_id = 0` 中占用 16 行 × 64 字节 = 1024 字节部分和空间（4 个 128 位通道每通道 16 字）。各阶段执行时序与数据路径如下表所示：

| K 分块序号 | 归约范围 $k$ | 帧与偏置控制 | 阵列顶行累加初值 `sum_in[0..15]` | 阵列底部输出 `systolic_sum[0..15]`（延迟 17 拍） | `ps_frame_store` 动作 |
| --- | --- | --- | --- | --- | --- |
| K-tile 0 | $[0, 15]$ | `frame_init=1`, `frame_final=0`, `bias_sleep=0` | `bias_in[0..15]`（INT32 偏置） | $P^{(0)}[i, j] = \mathrm{bias}[j] + \sum_{k=0}^{15} A[i, k] B[k, j]$ | 4 通道 128 位并行写入帧槽 0（共 16 行） |
| K-tile 1 | $[16, 31]$ | `frame_init=0`, `frame_final=0`, `bias_sleep=1` | `ps_data_out[0..15]`（回放 $P^{(0)}$） | $P^{(1)}[i, j] = P^{(0)}[i, j] + \sum_{k=16}^{31} A[i, k] B[k, j]$ | 预取回放帧槽 0 并在 17 拍后写回更新 $P^{(1)}$ |
| K-tile 2 | $[32, 47]$ | `frame_init=0`, `frame_final=0`, `bias_sleep=1` | `ps_data_out[0..15]`（回放 $P^{(1)}$） | $P^{(2)}[i, j] = P^{(1)}[i, j] + \sum_{k=32}^{47} A[i, k] B[k, j]$ | 预取回放帧槽 0 并在 17 拍后写回更新 $P^{(2)}$ |
| K-tile 3 | $[48, 63]$ | `frame_init=0`, `frame_final=1`, `bias_sleep=1` | `ps_data_out[0..15]`（回放 $P^{(2)}$） | $C[i, j] = P^{(2)}[i, j] + \sum_{k=48}^{63} A[i, k] B[k, j]$ | 预取回放后旁路帧写回，送入 `ps_result_ring_bridge` |

以 K-tile 0 中输出第 0 行的前两列 $P^{(0)}[0, 0]$ 与 $P^{(0)}[0, 1]$ 为例说明阵列内部 DiP 对角配对与齐拍流出过程：

1. **权重预加载与提交**：计算开始前，`kernel_loader` 连续 16 拍将对角重排后的权重块 $B[0..15, 0..15]$ 压入 `weight_prefetch`：第 0 列处理单元 `PE[p, 0]` 驻留 $B[p, 0]$（$p = 0, 1, \dots, 15$），第 1 列处理单元 `PE[p, 1]` 驻留 $B[(p + 1) \bmod 16, 1]$（即 `PE[0, 1]` 存 $B[1, 1]$，……，`PE[14, 1]` 存 $B[15, 1]$，`PE[15, 1]` 存 $B[0, 1]$）。第 16 拍末触发 `weight_commit`，同时下一块 K-tile 1 的权重可在新计算推进期间并行写入 `weight_prefetch` 以隐藏加载延迟。
2. **逐拍对角传播与列向累加**：在拍 $T = 0$，输入行向量 $A[0, 0..15]$ 齐发进入第 0 行，`bias_in[0..15]` 经 `sum_in_d1` 补拍对齐。拍 $T = 1$ 时，`PE[0, 0]` 计算 $\mathrm{bias}[0] + A[0, 0]\cdot B[0, 0]$，`PE[0, 1]` 计算 $\mathrm{bias}[1] + A[0, 1]\cdot B[1, 1]$；拍 $T = 2$ 时，输入激活向左下角移动一列（`PE[1, 0]` 接收来自 `PE[0, 1]` 的 $A[0, 1]$ 并乘以 $B[1, 0]$，`PE[1, 1]` 接收来自 `PE[0, 2]` 的 $A[0, 2]$ 并乘以 $B[2, 1]$），而部分和沿原列下传累加；至拍 $T = 16$，经环形回绕到达第 15 行的输入元素完成各自最后一拍乘加（`PE[15, 0]` 累加 $A[0, 15]\cdot B[15, 0]$，`PE[15, 1]` 累加 $A[0, 0]\cdot B[0, 1]$）。
3. **齐拍流出与跨块流水**：拍 $T = 17$ 时，16 列完整 INT32 部分和 $P^{(0)}[0, 0..15]$ 在底部 `systolic_sum[0..15]` 同时有效流出；随后的 15 个时钟周期内（$T = 18 \dots 32$），第 1 行至第 15 行结果逐拍连续流出并写入 `ps_frame_store` 帧槽 0。经过 K-tile 1、K-tile 2 两轮回放累加以及 K-tile 3 最终归约后，完整 16 × 16 矩阵的 INT32 最终累加结果（含偏置）每拍 16 个元素连续进入 `compute_core` 末级寄存器与 `ps_result_ring_bridge`，再由 `vec_requant` 按 4 通道主动拉取完成重量化与写回。

### 逐行权重选择

权重加载器的两个缓冲槽保留独立的描述符与响应标识。每个处理单元包含 `weight_active` 与 `weight_prefetch` 两组寄存器，分别保存当前计算权重与预取权重。`row_weight_select` 为每个物理行保存当前权重块的选择位；`weight_commit` 使第 0 行的选择位翻转，其余行每周期接收上一行的选择位。选择位、输入数据与部分和经过相同的寄存器级数，因此同一周期内不同物理行可以使用不同权重块。有效输入之间存在空隙时，选择位仍每周期向下传递。

`row_buffer_phase` 同步记录每行两组权重的物理相位。本周期进入该行的选择位与记录相位不同时产生 `row_commit_weight`，在该时钟边沿交换有效权重与预取权重；若同一边沿还接收到 `store_weight_req`，新写入的权重优先存入 `weight_prefetch`，`weight_active` 仍接收提交前的预取权重，权重切换不增加额外计算周期。完整权重块的 `SIZE` 次加载完成后允许提交该块，提交新块的同一周期即可开始加载下一块。算术、连续提交、复位与逐行权重验证见 [DiP 阵列测试](../verif/shared/cases/dip_array/README.md)、[权重加载测试](../verif/compute/dip_weights/README.md) 与 [计算单元测试](../verif/compute/core/README.md)。

### 单 K 分块的直接输出

当任务使用连续调度、权重驻留模式、INT8 输出、逐张量量化、零偏置地址且归约长度满足 `1 <= K <= SIZE` 时，顶层启用 `direct_final_stream`。令额外预留输出分块数为：

$$
E = \left\lceil \frac{\mathrm{SIZE} - 1 + 12}{\mathrm{SIZE}} \right\rceil
$$

其中 `SIZE - 1` 对应阵列中尚未排空的行数，12 对应输出与量化流水级数，在 `SIZE = 16` 时 `E = 2`。直接输出模式下每组同时为初始 K 与最终 K，阵列结果不创建部分和存储命令，直接经由输出桥接器与重量化流水写回；前一组末尾数据仍在阵列中推进时，下一组输入激活即可启动。

## 部分和存储与输出流水线

`ps_buffer` 按行接收阵列输出。需要跨 K 分块保留的每行部分和包含 16 个 INT32 值，占用 4 个 128 位字。`ps_frame_store` 根据帧编号、行号与行跨度计算固定存储地址，将 4 个字分布到 4 个部分和通道，并通过回放队列向阵列提供完整部分和行。`ps_window_scheduler` 为各个帧维护 K 分块进度，并在计算、部分和更新与必要输出完成后推进调度。

`rtl/npu/top/npu_output_pipeline.sv` 串联五个阶段完成最终输出激活（OA）结果的缓冲、重量化、可选残差融合与写回：`ps_result_ring_bridge` -> `vec_requant` -> `requant_to_oa_packer` -> `npu_fusion_add` -> `oa_writer`。

1. **`ps_result_ring_bridge`**：将通用矩阵乘法最终累加行写入共享部分和 SRAM 顶部环形区（在固定 4 通道模式下，多 K 最终拍原地覆写片上 SRAM 中既有的部分和缓存行，并使用 8 项行程编码段队列记录连续地址段；单 K 模式与向量模式直接从地址 0 循环使用）。权重驻留模式按 4 通道单存储体并发读取，输入驻留模式通过循环 4 存储体交错写入与 4 存储体并发转置读出完成行列转换。针对深度可分离卷积，桥接器另设独立 2 项寄存器直通队列，完全旁路共享部分和 SRAM，消除与 `vector_shared_store` 的端口争用。
2. **`vec_requant`**：采用 4 通道主动拉取式 7 级流水线（`REQUANT_LATENCY = 7`），按批次从 `ps_result_ring_bridge` 读取累加结果。权重驻留与深度可分离卷积共用 16 项紧凑逐通道参数寄存器（深度可分离卷积槽 1 另设独立缓存以对齐 2 项直通队列）；输入驻留模式采用 4 存储体同步寄存器堆单周期并发读出 4 路乘数与移位量。
3. **`requant_to_oa_packer` 与 `oa_writer`**：`requant_to_oa_packer` 在不消耗块随机存取存储器的前提下将 4 通道量化结果打包为 64 位总线拍，经 `npu_fusion_add` 送入 `oa_writer`，由后者按二维步长或深度可分离卷积标签查表地址提交 AXI4 写突发事务。

## 写回流式残差融合与向量引擎优化

### F1-A 写回流式残差融合

`rtl/npu/writeback/npu_fusion_add.sv` 实现面向 `Conv2D + ADD_S8` 残差块的写回流式融合单元，串联于 `requant_to_oa_packer` 与 `oa_writer` 之间。当 `cfg_fuse_add_en` 为 0 或处于向量任务时，该模块提供零周期组合旁路；当 `cfg_fuse_add_en` 为 1 且运行矩阵卷积任务时，写回融合通路接管输出分块，无需将卷积输出先写回主存储器再启动独立 `ADD_S8` 任务。

软件通过五个专用寄存器配置融合参数：`REG_FUSE_CTRL`（`0x15c`，包含融合使能位、8 位有符号输出零点以及激活裁剪上下限）、`REG_FUSE_RHS_BASE`（`0x160`，残差支路张量基地址）、`REG_FUSE_ZP`（`0x164`，两个 9 位有符号输入零点 `in1_zp` 与 `in2_zp`）、`REG_FUSE_OUT_MULT`（`0x168`，输出量化乘数）以及 `REG_FUSE_OUT_SHIFT`（`0x16c`，三个 6 位移位量 `s0_shift`、`s1_shift`、`s2_shift`）；主分支卷积输出与残差支路输入的量化乘数分别复用向量加法器既有的两个 32 位输入乘数寄存器（`0x0cc` 与 `0x0d4`）。

模块内部包含 32 拍 64 位宽的分块输入缓冲 `buf_a` 与残差缓冲 `buf_b`（覆盖单个最大 16 行 × 16 字节输出分块）以及 4 通道 × 8 项的 32 位累加缓冲 `buf_acc`。执行过程由五状态主状态机（`ST_WAIT_TILE`、`ST_COLLECT`、`ST_COMPUTE`、`ST_DRAIN`、`ST_OUT`）与四状态残差预取状态机（`RD_IDLE`、`RD_REQ`、`RD_WAIT`、`RD_DONE`）协同完成：

1. 在 `oa_writer` 发出分块几何参数后，残差预取状态机在卷积计算推进的同时，复用空闲的 `dw_rd` 读通道提前拉取残差支路分块；当输出行步长等于单行字节数且行数大于 1 时，硬件自动将多行读取合并为单次连续突发读。
2. 当卷积当前分块的最后一次拉取发出后，模块置位 `o_fuse_hold_fetch` 暂停 `vec_requant` 拉取下一分块，待当前分块收集完毕、残差预取完成且重量化流水排空后转入 `ST_COMPUTE`。
3. 融合计算以每子批 8 组（每组 4 个 INT8 元素）的粒度分 3 个阶段时分复用 `vec_requant` 的 4 通道 `i_vec_add_*` 通路：阶段 0 对卷积输出分块执行零点偏移与尺度缩放并写入累加缓存 `buf_acc`；阶段 1 对残差支路分块执行零点偏移与尺度缩放，并与提前 1 周期预读的 `buf_acc` 数据相加；阶段 2 执行输出尺度缩放、输出零点偏移与激活区间裁剪，将融合后的 INT8 结果原地覆写回输入分块缓存 `buf_a`。
4. 流水排空后进入 `ST_OUT`，将 `buf_a` 中的融合结果流式送往 `oa_writer` 写回主存储器，并撤销 `o_fuse_hold_fetch` 恢复下一分块拉取。

详细算子映射与实测收益见 [算子融合优化](opt_operator_fusion.md)。

### 64 位对齐向量加法突发单元

`rtl/npu/vector/vector_subsystem.sv` 中的 `vector_add_s8_burst` 模块为 64 位 AXI4 总线与 4 通道重量化配置提供对齐 `ADD_S8` 快速路径。当独立 `ADD_S8` 任务满足 8 字节地址对齐及长度要求时，该单元接管向量引擎控制，每次突发读写处理最多 8 拍（64 字节，按 2 个子批次、每子批次 8 组、每组 4 通道组织），并依据输入输出地址低位自动按 4 KiB 边界裁剪单次突发长度。模块内部使用 8 × 64 位缓冲 `buf_a`（原地复用存放输出）、8 × 64 位缓冲 `buf_b` 与 8 项 4 通道 32 位累加缓冲 `buf_acc`，在流水第 6 拍提前预读 `buf_acc` 至寄存器 `acc_wb_rd_q`，将读多路选择与 32 位加法器分隔至不同时钟周期。

### 向量引擎源与目的地址安全重叠检查

`rtl/npu/vector/vector_control.sv` 中的 `vector_config_check` 模块在范围检查阶段计算源地址与目的地址差值 `range_delta_q = range_base_q - output_base`，并据此放宽安全反向重叠限制（`safe_overlap_ok`），支持在片上共享暂存区或主存储器中紧凑复用张量缓冲区：

1. **`ADD_S8` 算子**：对第一输入（`range_index == 1`）与第二输入（`range_index == 2`），满足 `output_base <= input_base`（`range_delta_q[32] == 1'b0`）即允许重叠。
2. **`SOFTMAX_S8` 算子**：对输入张量（`range_index == 1`），满足 `output_base <= input_base` 即允许重叠。
3. **空间算子（深度可分离卷积与池化）**：对输入特征图（`range_index == 1`），在满足 `output_base <= input_base`、`output_w <= input_w`、偏移差值不小于安全余量字节数 `safe_margin_bytes_q` 且当输入通道数超过 `TILE` 时偏移差值满足通道字节对齐条件（等于安全余量字节数，或通道字节数为 2 的幂且低位对齐）的约束下，允许源与目的区间反向重叠。当步长满足 `stride_h >= 2`、`stride_w >= 2` 且 `pad_top < stride_h`、`pad_left < stride_w` 时，安全余量 `safe_margin_bytes_q` 为 0；否则为 `(pad_top × input_w + pad_left) × input_c` 字节（16 位模式乘以 2）。
4. **零阶优化向量模式**：指数移动平均模式（`zo_ema`，`range_index == 1`）与权重更新模式（`zo_upd`，`range_index == 2`）在 `output_base == range_base` 时允许原地覆写。

重叠安全性证明与静态内存规划策略见 [源与目的地址安全重叠与统一共享静态随机存取存储器](opt_src_dst_overlap.md)。

## 120 MHz Artix-7 时序收敛与面积瘦身设计

针对 Artix-7 FPGA 120 MHz 目标时钟频率、布线拥塞控制与 ASIC 逻辑深度约束，顶层接口、DMA 写通路与数据通路在多个关键节点引入了寄存器切分、扇出隔离与控制集瘦身结构：

| 所属模块 | 关键路径与面积优化措施 | 额外执行周期 |
| --- | --- | --- |
| `npu_axil_reg_if` | 将全部寄存器划分为异步低复位（小规模控制与握手触发器）、同步复位（非零初值与非影子配置寄存器）与无复位（纯数据与地址锁存寄存器）三级结构；FPGA 模式下引入 64×32 位按字节切分的分布式影子存储（`shadow_ram_b0..b3`）折叠 49 个读写寄存器的读回多路树，并在 `aw_accept` 拍完成影子槽预译码 | 0 周期 |
| `dma_register_buffer` 与 `axi_linear_block_dma` | 在 `rtl/npu/dma/block/axi_dual_block_dma.sv` 中实现环形 2 槽写寄存器缓冲 `dma_register_buffer`，将下游 `m_axi_wready` 扇出严格隔离在 3 个单比特控制触发器内，切断宽位写数据寄存器的高扇出使能路径；`axi_linear_block_dma` 采用 64 位分级字节左旋对齐网络 `g_write_rot_64b` 替代 128 位宽移位器 | 0 周期（稳态满吞吐） |
| `vector_subsystem`（P0） | 每拍寄存 `add_burst_eligible_q`，切断配置寄存器 `lhs_base` 经对齐资格判定进入向量启动门控的 20 级组合级联 | 0 周期 |
| `ps_result_ring_bridge`（P1-C2） | 预寄存输入驻留读槽位基址（拆分为低 4 位 `is_rd_base_lo_q`、高位 `is_rd_base_hi_q` 与高位加一 `is_rd_base_hi_p1_q`）及末行号 `is_rd_last_row_q`；将高扇出 `i_ram_rd_busy` 后置至末级选择，并以同拍更新的水位线预计算寄存器与 8 项行程编码段队列替代宽位减法链与 64 项逐行地址表 | 0 周期 |
| `vec_requant`（P1-C3） | 以 2 项全寄存输入缓冲（`in_buf_*_q` 与 `skid_*_q`）替代带组合旁路的滑移缓冲，隔断块随机存取存储器数据输出端口到乘法器输入端的组合路径；并将 `tile_row` 与 `tile_col` 更新使能与 `i_fetch_grant` 解耦至末级门控 | 固定增加 1 拍流水首项延迟，稳态吞吐不变 |
| `npu_matrix_engine`（P2-C5/C6） | 寄存偏置地址非零标志 `bias_base_nonzero`，并在 `frame_command_start` 边沿锁存当前帧偏置地址 `frame_exec_bias_addr_q` 与零值标志 `frame_exec_bias_zero_q` | 0 周期 |
| `vector_subsystem`（P2-S16）与 `vector_add_s8_burst` | 在 16 位空间路径 64 位偏置加法器输出端增设 1 项握手流水寄存器以切分 21 级 `wide_error_s1_q` 路径；在 `vector_add_s8_burst` 第 6 拍增设 `acc_wb_rd_q` 预读寄存器切分读多路器到 32 位加法器路径 | 16 位空间路径每元素增加 1 拍流水延迟；`ADD_S8` 突发路径 0 周期 |

## 软件配置与容量统计

软件通过只读能力寄存器查询共享总字节数、单存储体容量、允许的输入激活存储体掩码、当前跨层暂存区容量与部分和目录行数，为每层联合选择数据流模式、复用深度、三路存储体分配与部分和调度方式。TensorFlow Lite for Microcontrollers（TFLM）在准备阶段保存配置，在执行阶段提交描述符；启用硬件命令流模式后，离线编译器在编译期完成整个模型的算子融合决策、三路共享存储体动态分区与片上暂存区地址规划，并生成供单条 TFLM 自定义算子加载执行的 64 位命令流二进制块。

当前构建使用固定 INT32 部分和存储，软件通过 `REG_PS_CONTROL`（`0x120`）配置工作区执行方式。完整容量统计覆盖统一共享 SRAM、元数据、输出打包缓冲、窗口缓存、固定队列与阵列状态，并使用当前源码的 Verilator 展开结果核对，统计口径见 [容量说明](capacity.md)。
