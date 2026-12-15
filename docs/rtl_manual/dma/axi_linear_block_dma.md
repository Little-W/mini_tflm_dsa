# `axi_linear_block_dma`

源码：[`axi_linear_block_dma.sv`](../../../rtl/npu/dma/block/axi_linear_block_dma.sv)，配套封装与仲裁源码见 [`axi_dual_block_dma.sv`](../../../rtl/npu/dma/block/axi_dual_block_dma.sv) 与 [`axi_block_dma_arbiter.sv`](../../../rtl/npu/dma/block/axi_block_dma_arbiter.sv)。模块独立管理块读取引擎与块写入引擎，允许读写两条通路并行推进。

![线性块 DMA 写数据融合旋转、两槽环形缓冲与读写并发仲裁结构](../figures/dma/linear-write-data-flow.png)

可编辑图源：[linear-write-data-flow.drawio](../figures/dma/linear-write-data-flow.drawio)。图示 `axi_linear_block_dma` 的 64 位两级融合字节旋转器、封装层两槽环形写数据缓冲 `dma_register_buffer`、跨页保护模块 `axi_write_page_guard`、无乘法器读合并流水以及 `axi_block_dma_arbiter` 的读写独立并发仲裁关系。

## 块读取流水与无乘法器合并机制

读取接口通过 `rd_start`、`rd_start_ready`、`rd_tag` 以及 `rd_base_addr`、`rd_row_stride`、`rd_rows_to_read`、`rd_valid_cols`、`rd_burst_len_m1`、`rd_slot_id`、`rd_use_16bits`、`rd_bypass_guard`、`rd_lhs_zp` 接收块读命令，接收条件为 `rd_start && rd_start_ready && !abort`。模块按接收顺序维护深度为 `RD_CONTEXT_DEPTH` 的响应上下文队列，随寄存后的读取数据输出 `rd_response_tag`，并在最后一行最后一拍被接收时置位 `rd_finish_beat` 与 `rd_finish_tag`，随后在下一寄存周期拉高 `rd_done`。

读地址拆分兼顾 `DMA_MAX_BYTES` 与 4 KiB 页边界，并通过以下电路结构实现 DSP 消耗从 1 降至 0 且最大组合逻辑级数收敛至 9 级（`max_lvl = 9`）：

- **无乘法器多行连续读合并**：当多行地址连续（步长等于单行字节数）时，模块将合并拍数计算拆分为单拍快速路径（`rd_merge_1beat`）与两拍 4×8 移位累加流水（`RD_ISSUE_MERGE_LO` 随后进入 `RD_ISSUE_MERGE_HI`）。第一拍用 `rd_cfg_rows_u8[3:0]` 与 `rd_plan_remaining[7:0]` 移位累加得到低位部分积 `rd_merge_lo_q`，第二拍计算高位部分积 `rd_merge_hi_q` 并合成总拍数 `rd_merge_total_comb = {4'd0, rd_merge_lo_q} + {rd_merge_hi_q, 4'd0}`，在判定未超 256 拍上限（`rd_merge_fits_256`）后直接发出合并读突发，消除了原实现中的 1 个 DSP 乘法器。
- **16+16 进位选择地址更新（`g_rd_addr_csel`）**：32 位行地址与突发地址累加拆分为低 16 位与高 16 位进位选择结构（借助 `rd_cmd_next_lo_q` 预计算），将地址加法进位链深度由 8 级压减至 4 级。
- **非对齐拼接与元素解包**：对起始地址或行步长导致的非对齐读取，模块拼接相邻总线字并按字节偏移截取有效数据；解包通道输出 `wr_slot`、`wr_row`、`wr_col_base`、`wr_data`、`wr_valid` 与 `wr_use_16bits`，元素经过符号扩展并与 `rd_lhs_zp` 相加，超出 `rd_valid_cols` 的列置零；同时通过 `rd_raw_data` 与 `rd_raw_valid` 提供原始总线数据流。`rd_bypass_guard` 透传至 `m_axi_ar_bypass_guard`，供下游地址守卫逻辑决定是否跳过外部范围检查。

## 块写入融合旋转与两槽环形写数据缓冲

写入接口在 `wr_start && !wr_busy && !abort` 时接收 `wr_base_addr`、`wr_row_stride`、`wr_rows_to_write` 与 `wr_burst_len_m1`，并通过 `src_wvalid && src_wready` 接收上游写回数据 `src_wdata` 与字节掩码 `src_wmask`。写路径包含以下时序与反压隔离机制：

- **64 位两级融合字节旋转器（`g_write_rot_64b`，`max_lvl = 9`）**：写对齐数据通路不再使用 128 位桶形移位器加多层按位或与跨界选择树，而是改为两级融合旋转结构——第一级依据 `wr_row_offset[1:0]` 执行 4:1 字节旋转，第二级依据 `wr_row_offset[2]` 执行 32 位高低半字交换，随后在单级多路选择器中同时完成尾部拼接（`use_tail_byte`）与中止零掩码选通。写地址同样采用 16+16 进位选择结构（`g_wr_addr_csel` 与 `wr_cmd_next_lo_q`）。
- **中止排空保护**：`abort` 置位时，模块保持已有效且等待接收的当前写数据拍；该拍完成握手后，已发出的写地址所对应的剩余写数据拍以全零字节使能排空，最后写响应返回后于寄存周期拉高 `wr_done`。
- **两槽环形写数据缓冲（`dma_register_buffer`，`max_lvl = 1`）**：在 [`axi_dual_block_dma.sv`](../../../rtl/npu/dma/block/axi_dual_block_dma.sv) 中，`u_write_data_buffer` 部署在 `axi_linear_block_dma` 的写数据输出与 `axi_write_page_guard` 之间（位宽 `p_width = BUS_WIDTH + BUS_WIDTH/8 + 1`，64 位总线为 73 位，承载 `wdata`、`wstrb` 与 `wlast`；读地址通道同步部署 `u_read_address_buffer`）。该缓冲采用 2 槽环形队列（`slot0_data_q`、`slot1_data_q`、`wr_ptr_q`、`rd_ptr_q`、`valid_q`、`ready_q`），其端口直接寄存输出 `o_ready = ready_q`、`o_valid = valid_q`，输出数据仅经过 1 级 2:1 选择 `rd_ptr_q`。两个数据槽寄存器均不带复位，`i_data` 直连寄存器 D 端，写使能仅由上游握手条件 `accept_input && !wr_ptr_q` 与 `accept_input && wr_ptr_q` 驱动，完全不依赖下游 `m_axi_wready`。这一结构切断了下游 `m_axi_wready` 的高扇出与上游 `axi_linear_block_dma` 内部反压组合逻辑之间的耦合，该级寄存器到寄存器组合级数收敛至 `max_lvl = 1`。

![两槽环形写数据缓冲下游反压与指针翻转时序](../figures/dma/ring-write-buffer-handshake.png)

上图展示 `dma_register_buffer` 在下游 `guard_wready`（对应下游写通道反压）拉低时的两槽吸收过程：第 1 拍接收 `D0` 写入 `slot0_data_q` 并翻转 `wr_ptr_q`；第 2 拍下游反压期间，`ready_q` 仍为高，上游继续将 `D1` 写入 `slot1_data_q` 而不受 `guard_wready` 组合阻塞；第 3 拍两槽满后 `ready_q` 拉低反压上游；第 4 拍下游恢复就绪后依次经 `rd_ptr_q` 翻转输出 `D0`、`D1`，并在第 5 拍同步吸收 `D2`。可编辑源：[ring-write-buffer-handshake.json5](../figures/dma/ring-write-buffer-handshake.json5)，[SVG](../figures/dma/ring-write-buffer-handshake.svg)。

![AXI 最后一次写数据传输等待接收的时序](../figures/dma/linear-write-stall.png)

上图展示多拍写突发最后一拍等待下游 `m_axi_wready` 的保持行为：暂停期间 `m_axi_wdata`、`m_axi_wstrb` 与 `m_axi_wlast` 保持稳定，`m_axi_wvalid && m_axi_wready` 成立的时钟上升沿完成末拍传输。可编辑源：[linear-write-stall.json5](../figures/dma/linear-write-stall.json5)，[SVG](../figures/dma/linear-write-stall.svg)，[离线查看页面](../figures/dma/linear-write-stall.html)。

## 具体数值与地址对齐举例

1. **无乘法器连续多行读合并举例**：设读请求配置 `rd_base_addr = 0x1002_0000`、`rd_rows_to_read = 4`、`rd_row_stride = 64` 字节、`rd_burst_len_m1 = 7`（64 位总线下每行 8 拍 × 8 字节 = 64 字节）。由于行步长等于单行字节数且地址连续，逻辑在 `RD_ISSUE_MERGE_LO` 与 `RD_ISSUE_MERGE_HI` 两拍内通过 4×8 移位累加算出总拍数 `4 × 8 = 32` 拍（未超 256 拍上限，`rd_merge_fits_256 = 1`），合并发出单笔 `m_axi_araddr = 0x1002_0000`、`m_axi_arlen = 31`（32 拍）、`m_axi_arsize = 3'b011` 的突发读请求，替代原有的 4 笔 8 拍突发。
2. **64 位写旋转与两槽环形缓冲举例**：设写回起始地址 `wr_base_addr = 0x1008_0003`（`wr_row_offset[2:0] = 3'b011`）。`g_write_rot_64b` 第一级按 `wr_row_offset[1:0] = 3` 执行字节旋转，第二级按 `wr_row_offset[2] = 0` 保持高低 32 位半字顺序，并在末级融合选择器生成首拍有效字节掩码 `8'b1111_1000`；随后将 73 位载荷（64 位 `wdata` + 8 位 `wstrb` + 1 位 `wlast`）写入 `u_write_data_buffer` 的 `slot0_data_q` 或 `slot1_data_q`，使上游写逻辑与下游 `m_axi_wready` 完全隔离。

## 仲裁器写后读并发约束与死锁防护

在 [`axi_block_dma_arbiter.sv`](../../../rtl/npu/dma/block/axi_block_dma_arbiter.sv) 中，读仲裁引擎与写仲裁引擎在物理上完全解耦并保持并发执行约束：

- **独立读引擎仲裁**：读通道按固定优先级 `C_DW > C_KERNEL > C_QUANT > C_BIAS > C_IA > C_WINDOW` 仲裁 6 类客户端请求，总在途读事务受 `rd_pending_count < 4` 约束（卷积模式下收紧至 `< 2`，其中 `C_KERNEL` 允许最多 2 笔在途预取）。读仲裁逻辑不检查写引擎状态，不受写通道占用或写响应等待的阻塞。
- **独立写引擎仲裁**：写通道在深度卷积写回（`dw_wr_req`）与矩阵输出写回（`oa_req`）之间通过 `wr_active`、`wr_started` 与 `wr_owner_dw` 互斥仲裁。写命令发射不检查读队列在途计数，不受读通道忙碌状态门控。
- **ResNet-8 输入驻留（IS）模式死锁防护**：在 ResNet-8 等卷积网络的输入驻留（IS）执行模式下，计算阵列持续产生输出分块并写入输出先进先出缓冲，必须依靠写引擎并发将输出激活（OA）写回片外或片上共享暂存区（Scratchpad）以腾出缓冲空间；与此同时，读引擎必须继续预取下一组权重与输入激活，才能推动当前计算组完成。仲裁器保留既有写后读并发约束，禁止将读通道与写通道强行串行化或互锁，从而避免了“输出缓冲满阻止计算推进、读通道被写通道阻塞导致输入无法到达”的环形反压死锁。

## 逐端口参考

参数默认值：`DATA_WIDTH = 16`、`SIZE = 16`、`BUS_WIDTH = 32`、`REG_WIDTH = 32`、`CACHE_BLOCKS = 4`、`DMA_MAX_BYTES = 256 * (BUS_WIDTH / 8)`、`READ_OUTSTANDING = 4`、`RD_CONTEXT_DEPTH = 4`、`RD_TAG_WIDTH = 3`、`WRITE_OUTSTANDING = READ_OUTSTANDING`。

### `axi_linear_block_dma` 端口

| 端口 | 方向 | 位宽或类型 | 功能 | 时序与使用条件 |
| --- | --- | --- | --- | --- |
| `clk` | input | `1 位` | 工作时钟 | 上升沿触发 |
| `rst_n` | input | `1 位` | 低有效复位 | 低电平有效；状态在时钟上升沿复位 |
| `abort` | input | `1 位` | 中止当前传输并清空未完成命令状态 | 有效时抑制新命令并按零掩码排空已接收写突发 |
| `rd_start` | input | `1 位` | 块读取：启动本次块传输 | `rd_start && rd_start_ready && !abort` 时于上升沿接收读命令 |
| `rd_start_ready` | output | `1 位` | 读命令队列可接收新命令 | 组合就绪输出 |
| `rd_tag` | input | `[RD_TAG_WIDTH-1:0]` | 读命令携带的客户端标签 | 随读命令接收锁存 |
| `rd_response_tag` | output | `[RD_TAG_WIDTH-1:0]` | 当前读取数据对应的客户端标签 | 与对应的有效读取数据同周期使用 |
| `rd_finish_tag` | output | `[RD_TAG_WIDTH-1:0]` | 当前完成事件对应的客户端标签 | `rd_finish_beat` 有效时标识完成的读命令 |
| `rd_base_addr` | input | `[REG_WIDTH-1:0]` | 块读取：本次传输的首字节地址 | 随读命令接收锁存 |
| `rd_row_stride` | input | `[REG_WIDTH-1:0]` | 块读取：相邻传输行的字节步长 | 随读命令接收锁存 |
| `rd_rows_to_read` | input | `[REG_WIDTH-1:0]` | 块读取：本次块传输的行数 | 随读命令接收锁存 |
| `rd_valid_cols` | input | `[REG_WIDTH-1:0]` | 块读取：每行实际有效的元素数 | 随读命令接收锁存 |
| `rd_burst_len_m1` | input | `[7:0]` | 块读取：每行突发传输拍数减一 | 随读命令接收锁存 |
| `rd_slot_id` | input | `[((CACHE_BLOCKS <= 1) ? 1 : $clog2(CACHE_BLOCKS))-1:0]` | 块读取：读取结果写入的缓存槽号 | 随读命令接收锁存 |
| `rd_use_16bits` | input | `1 位` | 块读取：输入元素采用 16 位格式 | 随读命令接收锁存 |
| `rd_bypass_guard` | input | `1 位` | 块读取：旁路下游读地址范围守卫；默认 `1'b0` | 随读命令接收并透传至 `m_axi_ar_bypass_guard` |
| `rd_lhs_zp` | input | `signed [DATA_WIDTH-1:0]` | 块读取：输入元素的有符号零点 | 随读命令接收锁存 |
| `rd_busy` | output | `1 位` | 块读取：块传输正在执行 | 组合状态输出 |
| `rd_done` | output | `1 位` | 块读取：本次块传输完成 | 最后一行的最后一次数据传输被接收后，在后续寄存周期有效 |
| `rd_finish_beat` | output | `1 位` | 当前接收数据拍结束一个读命令 | 最后一行的末个读取数据拍接收时有效 |
| `wr_start` | input | `1 位` | 块写入：启动本次块传输 | `wr_start && !wr_busy && !abort` 时于上升沿接收写命令 |
| `wr_base_addr` | input | `[REG_WIDTH-1:0]` | 块写入：本次传输的首字节地址 | 随写命令接收锁存 |
| `wr_row_stride` | input | `[REG_WIDTH-1:0]` | 块写入：相邻传输行的字节步长 | 随写命令接收锁存 |
| `wr_rows_to_write` | input | `[REG_WIDTH-1:0]` | 块写入：本次写入的行数 | 随写命令接收锁存 |
| `wr_burst_len_m1` | input | `[7:0]` | 块写入：每行突发传输拍数减一 | 随写命令接收锁存 |
| `wr_busy` | output | `1 位` | 块写入：块传输正在执行 | 组合状态输出 |
| `wr_done` | output | `1 位` | 块写入：本次块传输完成 | 最后写响应接收或中止事务排空后的寄存周期有效 |
| `src_wdata` | input | `[BUS_WIDTH-1:0]` | 来自写回客户端的总线数据 | `src_wvalid && src_wready` 时于上升沿传输 |
| `src_wmask` | input | `[BUS_WIDTH/8-1:0]` | 来自写回客户端的逐字节有效掩码 | `src_wvalid && src_wready` 时于上升沿传输 |
| `src_wvalid` | input | `1 位` | 写回客户端提供有效数据拍 | `src_wvalid && src_wready` 时于上升沿传输 |
| `src_wready` | output | `1 位` | 写引擎可接收当前数据拍 | `src_wvalid && src_wready` 时于上升沿传输 |
| `m_axi_arvalid` | output | `1 位` | 存储侧 AXI：读地址请求有效 | `m_axi_arvalid && m_axi_arready` 时于上升沿传输 |
| `m_axi_arready` | input | `1 位` | 存储侧 AXI：可接收读地址请求 | `m_axi_arvalid && m_axi_arready` 时于上升沿传输 |
| `m_axi_ar_bypass_guard` | output | `1 位` | 存储侧 AXI：当前读突发旁路地址守卫标志 | 与 `m_axi_arvalid` 同周期有效 |
| `m_axi_araddr` | output | `[REG_WIDTH-1:0]` | 存储侧 AXI：读突发首字节地址 | `m_axi_arvalid` 有效时有效 |
| `m_axi_arlen` | output | `[7:0]` | 存储侧 AXI：读突发传输拍数减一 | `m_axi_arvalid` 有效时有效 |
| `m_axi_arsize` | output | `[2:0]` | 存储侧 AXI：每个读数据拍字节数的二进制对数 | `m_axi_arvalid` 有效时有效 |
| `m_axi_arburst` | output | `[1:0]` | 存储侧 AXI：读突发地址递增类型 | `m_axi_arvalid` 有效时有效 |
| `m_axi_rvalid` | input | `1 位` | 存储侧 AXI：读响应数据有效 | `m_axi_rvalid && m_axi_rready` 时于上升沿传输 |
| `m_axi_rready` | output | `1 位` | 存储侧 AXI：可接收读响应数据 | `m_axi_rvalid && m_axi_rready` 时于上升沿传输 |
| `m_axi_rdata` | input | `[BUS_WIDTH-1:0]` | 存储侧 AXI：读响应数据 | `m_axi_rvalid` 有效时有效 |
| `m_axi_rresp` | input | `[1:0]` | 存储侧 AXI：读响应状态码 | `m_axi_rvalid` 有效时有效 |
| `m_axi_rlast` | input | `1 位` | 存储侧 AXI：当前读突发的最后一个数据拍 | `m_axi_rvalid` 有效时有效 |
| `m_axi_awvalid` | output | `1 位` | 存储侧 AXI：写地址请求有效 | `m_axi_awvalid && m_axi_awready` 时于上升沿传输 |
| `m_axi_awready` | input | `1 位` | 存储侧 AXI：可接收写地址请求 | `m_axi_awvalid && m_axi_awready` 时于上升沿传输 |
| `m_axi_awaddr` | output | `[REG_WIDTH-1:0]` | 存储侧 AXI：写突发首字节地址 | `m_axi_awvalid` 有效时有效 |
| `m_axi_awlen` | output | `[7:0]` | 存储侧 AXI：写突发传输拍数减一 | `m_axi_awvalid` 有效时有效 |
| `m_axi_awsize` | output | `[2:0]` | 存储侧 AXI：每个写数据拍字节数的二进制对数 | `m_axi_awvalid` 有效时有效 |
| `m_axi_awburst` | output | `[1:0]` | 存储侧 AXI：写突发地址递增类型 | `m_axi_awvalid` 有效时有效 |
| `m_axi_wvalid` | output | `1 位` | 存储侧 AXI：写数据有效 | `m_axi_wvalid && m_axi_wready` 时于上升沿传输 |
| `m_axi_wready` | input | `1 位` | 存储侧 AXI：可接收写数据 | `m_axi_wvalid && m_axi_wready` 时于上升沿传输 |
| `m_axi_wdata` | output | `[BUS_WIDTH-1:0]` | 存储侧 AXI：待写入的总线数据 | `m_axi_wvalid` 有效时有效 |
| `m_axi_wstrb` | output | `[BUS_WIDTH/8-1:0]` | 存储侧 AXI：写数据逐字节使能 | `m_axi_wvalid` 有效时有效 |
| `m_axi_wlast` | output | `1 位` | 存储侧 AXI：当前写突发的最后一个数据拍 | `m_axi_wvalid` 有效时有效 |
| `m_axi_bvalid` | input | `1 位` | 存储侧 AXI：写响应有效 | `m_axi_bvalid && m_axi_bready` 时于上升沿传输 |
| `m_axi_bready` | output | `1 位` | 存储侧 AXI：可接收写响应 | `m_axi_bvalid && m_axi_bready` 时于上升沿传输 |
| `m_axi_bresp` | input | `[1:0]` | 存储侧 AXI：写响应状态码 | `m_axi_bvalid` 有效时有效 |
| `wr_slot` | output | `[((CACHE_BLOCKS <= 1) ? 1 : $clog2(CACHE_BLOCKS))-1:0]` | 解包结果写入的缓存槽号 | `wr_valid` 对应通道有效时使用，无反压 |
| `wr_row` | output | `[$clog2(SIZE)-1:0]` | 解包结果在矩阵块内的行号 | `wr_valid` 对应通道有效时使用，无反压 |
| `wr_col_base` | output | `[$clog2(SIZE)-1:0]` | 解包结果首通道在矩阵块内的列号 | `wr_valid` 对应通道有效时使用，无反压 |
| `wr_data` | output | `signed [DATA_WIDTH-1:0]；数组 [BUS_WIDTH/8]` | 解包后写入缓存的有符号元素数组 | `wr_valid` 对应通道有效时使用，无反压 |
| `wr_valid` | output | `1 位；数组 [BUS_WIDTH/8]` | 解包结果各通道的写入有效标记 | `wr_valid` 对应通道有效时使用，无反压 |
| `wr_use_16bits` | output | `1 位` | 当前解包结果采用 16 位格式 | `wr_valid` 对应通道有效时使用，无反压 |
| `rd_raw_data` | output | `[BUS_WIDTH-1:0]` | 块读取：未经元素解包的总线读取数据 | `rd_raw_valid` 为 1 时有效 |
| `rd_raw_valid` | output | `1 位` | 块读取：原始总线读取数据有效 | 指示 `rd_raw_data` 有效 |
| `rd_error` | output | `1 位` | 块读取：本次块传输出现响应或范围错误 | `rd_done` 有效时给出该完成命令的错误状态 |
| `wr_error` | output | `1 位` | 块写入：本次块传输出现响应或范围错误 | `wr_done` 有效时给出该完成命令的错误状态 |
