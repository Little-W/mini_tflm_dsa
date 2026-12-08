# axi_linear_block_dma

### `axi_linear_block_dma`

源码：[axi_linear_block_dma.sv](../../../rtl/npu/dma/block/axi_linear_block_dma.sv)。模块分别管理块读取与块写入，可同时执行两者。

![线性块 DMA 写数据选择](../figures/dma/linear-write-data-flow.png)

图中展示写数据和字节掩码的组合选择，写数据有效性和传输仍由 `m_axi_wvalid && m_axi_wready` 决定。中止时若已有写数据等待接收，控制器先保存并继续提供该数据及掩码；保存的数据被接收后，剩余数据的掩码置零。可编辑图源为 [linear-write-data-flow.drawio](../figures/dma/linear-write-data-flow.drawio)，另提供 [SVG](../figures/dma/linear-write-data-flow.svg)。

读取接口使用 `rd_start`、`rd_start_ready`、`rd_tag` 和 `rd_base_addr`、`rd_row_stride`、`rd_rows_to_read`、`rd_valid_cols`、`rd_burst_len_m1`、`rd_slot_id`、`rd_use_16bits`、`rd_lhs_zp`。接收条件包含 `rd_start && rd_start_ready && !abort`。已接收描述符按顺序保存响应上下文，`rd_response_tag` 随寄存后的数据提供，`rd_finish_tag` 标识当前完成的描述符。`rd_finish_beat` 在最后一行的最后一个响应拍被接收时有效；`rd_done` 在后续寄存周期有效。`rd_error` 汇总读取响应错误。

读地址按 `DMA_MAX_BYTES` 和 4 KiB 页边界划分。对于起始地址或行步长导致的非对齐读取，模块拼接相邻总线字并按字节偏移选择有效数据；输出通过 `wr_slot`、`wr_row`、`wr_col_base`、`wr_data`、`wr_valid` 和 `wr_use_16bits` 给出，同时提供 `rd_raw_*` 原始数据。元素经过符号扩展与 `rd_lhs_zp` 相加，超出有效列的元素数据为零。

写入接口由 `wr_start` 和 `wr_base_addr`、`wr_row_stride`、`wr_rows_to_write`、`wr_burst_len_m1` 提供命令；`src_wvalid && src_wready` 接收 `src_wdata` 和字节掩码 `src_wmask`。模块按行地址进行字节移位，拆分跨页突发，通过 `m_axi_aw*`、`m_axi_w*` 和 `m_axi_b*` 完成写入。`abort` 出现时，已经有效且等待接收的写数据拍得到保持，已接收写地址对应的剩余突发使用零字节使能排空。

![AXI 最后一次写数据传输等待接收的时序](../figures/dma/linear-write-stall.png)

图示已接收写地址的多拍突发，其最后一拍在 `m_axi_wvalid` 有效后等待下游 `m_axi_wready`。图中上游在暂停期间保持源数据和字节掩码，并且 `abort` 保持无效。等待期间 `m_axi_wdata`、`m_axi_wstrb` 和 `m_axi_wlast` 保持，`m_axi_wvalid` 与 `m_axi_wready` 均有效的上升沿完成该拍传输。图中等待周期仅为示例，实际等待时间由下游决定。可编辑源为 [linear-write-stall.json5](../figures/dma/linear-write-stall.json5)，另提供 [SVG](../figures/dma/linear-write-stall.svg) 和[离线查看页面](../figures/dma/linear-write-stall.html)。

线性 DMA 与双通道 DMA 使用相同的 AXI 主设备信号命名，数据宽度为 `BUS_WIDTH`，地址宽度为 `REG_WIDTH`。读地址、读数据、写地址、写数据和写响应五个通道的各信号分别列于对应模块的逐端口表。

写命令在 `wr_start && !wr_busy && !abort` 时接收；最后一个写响应被接收后产生寄存的 `wr_done`。请求地址和数据通道各自等待对方就绪，读写通道可独立推进。


## 逐端口参考

位宽保留 RTL 中的参数表达式；数组维度按声明列出。具体命令接收、复位和响应行为见本文件的模块说明。

### `axi_linear_block_dma` 端口
| 端口 | 方向 | 位宽或类型 | 功能 | 时序与使用条件 |
|---|---|---|---|---|
| `clk` | input | `1 位` | 工作时钟 | 上升沿触发 |
| `rst_n` | input | `1 位` | 低有效复位 | 低电平有效；状态在时钟上升沿复位 |
| `abort` | input | `1 位` | 中止当前传输并清空未完成命令状态 | 有效时抑制新命令并处理已接收事务 |
| `rd_start` | input | `1 位` | 块读取：启动本次块传输 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_start_ready` | output | `1 位` | 读命令队列可接收新命令 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_tag` | input | `[RD_TAG_WIDTH-1:0]` | 读命令携带的客户端标签 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_response_tag` | output | `[RD_TAG_WIDTH-1:0]` | 当前读取数据对应的客户端标签 | 与对应的有效读取数据同周期使用 |
| `rd_finish_tag` | output | `[RD_TAG_WIDTH-1:0]` | 当前完成事件对应的客户端标签 | rd_finish_beat 有效时标识完成的读命令 |
| `rd_linear_read_mode` | input | `1 位` | 块读取：启用逐行单拍读取模式 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_base_addr` | input | `[REG_WIDTH-1:0]` | 块读取：本次传输的首字节地址 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_row_stride` | input | `[REG_WIDTH-1:0]` | 块读取：相邻传输行的字节步长 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_rows_to_read` | input | `[REG_WIDTH-1:0]` | 块读取：本次块传输的行数 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_valid_cols` | input | `[REG_WIDTH-1:0]` | 块读取：每行实际有效的元素数 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_burst_len_m1` | input | `[7:0]` | 块读取：每行突发传输拍数减一 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_slot_id` | input | `[((CACHE_BLOCKS <= 1) ? 1 : $clog2(CACHE_BLOCKS))-1:0]` | 块读取：读取结果写入的缓存槽号 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_use_16bits` | input | `1 位` | 块读取：输入元素采用 16 位格式 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_lhs_zp` | input | `signed [REG_WIDTH-1:0]` | 块读取：输入元素的有符号零点 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_busy` | output | `1 位` | 块读取：块传输正在执行 | 组合状态输出 |
| `rd_done` | output | `1 位` | 块读取：本次块传输完成 | 最后一行的最后一次数据传输被接收后，在后续寄存周期有效 |
| `rd_finish_beat` | output | `1 位` | 当前接收数据拍结束一个读命令 | 最后一行的末个读取数据拍接收时有效 |
| `wr_start` | input | `1 位` | 块写入：启动本次块传输 | wr_start && !wr_busy && !abort 时于上升沿接收写命令 |
| `wr_base_addr` | input | `[REG_WIDTH-1:0]` | 块写入：本次传输的首字节地址 | wr_start && !wr_busy && !abort 时于上升沿接收写命令 |
| `wr_row_stride` | input | `[REG_WIDTH-1:0]` | 块写入：相邻传输行的字节步长 | wr_start && !wr_busy && !abort 时于上升沿接收写命令 |
| `wr_rows_to_write` | input | `[REG_WIDTH-1:0]` | 块写入：本次写入的行数 | wr_start && !wr_busy && !abort 时于上升沿接收写命令 |
| `wr_burst_len_m1` | input | `[7:0]` | 块写入：每行突发传输拍数减一 | wr_start && !wr_busy && !abort 时于上升沿接收写命令 |
| `wr_busy` | output | `1 位` | 块写入：块传输正在执行 | 组合状态输出 |
| `wr_done` | output | `1 位` | 块写入：本次块传输完成 | 最后写响应接收或中止事务排空后的寄存周期有效 |
| `src_wdata` | input | `[BUS_WIDTH-1:0]` | 来自写回客户端的总线数据 | src_wvalid && src_wready 时于上升沿传输 |
| `src_wmask` | input | `[BUS_WIDTH/8-1:0]` | 来自写回客户端的逐字节有效掩码 | src_wvalid && src_wready 时于上升沿传输 |
| `src_wvalid` | input | `1 位` | 写回客户端提供有效数据拍 | src_wvalid && src_wready 时于上升沿传输 |
| `src_wready` | output | `1 位` | 写引擎可接收当前数据拍 | src_wvalid && src_wready 时于上升沿传输 |
| `m_axi_arvalid` | output | `1 位` | 存储侧 AXI：读地址请求有效 | m_axi_arvalid && m_axi_arready 时于上升沿传输 |
| `m_axi_arready` | input | `1 位` | 存储侧 AXI：可接收读地址请求 | m_axi_arvalid && m_axi_arready 时于上升沿传输 |
| `m_axi_araddr` | output | `[REG_WIDTH-1:0]` | 存储侧 AXI：读突发首字节地址 | m_axi_arvalid 有效时表示当前拍；m_axi_arvalid && m_axi_arready 时传输 |
| `m_axi_arlen` | output | `[7:0]` | 存储侧 AXI：读突发传输拍数减一 | m_axi_arvalid 有效时表示当前拍；m_axi_arvalid && m_axi_arready 时传输 |
| `m_axi_arsize` | output | `[2:0]` | 存储侧 AXI：每个读数据拍字节数的二进制对数 | m_axi_arvalid 有效时表示当前拍；m_axi_arvalid && m_axi_arready 时传输 |
| `m_axi_arburst` | output | `[1:0]` | 存储侧 AXI：读突发地址递增类型 | m_axi_arvalid 有效时表示当前拍；m_axi_arvalid && m_axi_arready 时传输 |
| `m_axi_rvalid` | input | `1 位` | 存储侧 AXI：读响应数据有效 | m_axi_rvalid && m_axi_rready 时于上升沿传输 |
| `m_axi_rready` | output | `1 位` | 存储侧 AXI：可接收读响应数据 | m_axi_rvalid && m_axi_rready 时于上升沿传输 |
| `m_axi_rdata` | input | `[BUS_WIDTH-1:0]` | 存储侧 AXI：读响应数据 | m_axi_rvalid 有效时表示当前拍；m_axi_rvalid && m_axi_rready 时传输 |
| `m_axi_rresp` | input | `[1:0]` | 存储侧 AXI：读响应状态码 | m_axi_rvalid 有效时表示当前拍；m_axi_rvalid && m_axi_rready 时传输 |
| `m_axi_rlast` | input | `1 位` | 存储侧 AXI：当前读突发的最后一个数据拍 | m_axi_rvalid 有效时表示当前拍；m_axi_rvalid && m_axi_rready 时传输 |
| `m_axi_awvalid` | output | `1 位` | 存储侧 AXI：写地址请求有效 | m_axi_awvalid && m_axi_awready 时于上升沿传输 |
| `m_axi_awready` | input | `1 位` | 存储侧 AXI：可接收写地址请求 | m_axi_awvalid && m_axi_awready 时于上升沿传输 |
| `m_axi_awaddr` | output | `[REG_WIDTH-1:0]` | 存储侧 AXI：写突发首字节地址 | m_axi_awvalid 有效时表示当前拍；m_axi_awvalid && m_axi_awready 时传输 |
| `m_axi_awlen` | output | `[7:0]` | 存储侧 AXI：写突发传输拍数减一 | m_axi_awvalid 有效时表示当前拍；m_axi_awvalid && m_axi_awready 时传输 |
| `m_axi_awsize` | output | `[2:0]` | 存储侧 AXI：每个写数据拍字节数的二进制对数 | m_axi_awvalid 有效时表示当前拍；m_axi_awvalid && m_axi_awready 时传输 |
| `m_axi_awburst` | output | `[1:0]` | 存储侧 AXI：写突发地址递增类型 | m_axi_awvalid 有效时表示当前拍；m_axi_awvalid && m_axi_awready 时传输 |
| `m_axi_wvalid` | output | `1 位` | 存储侧 AXI：写数据有效 | m_axi_wvalid && m_axi_wready 时于上升沿传输 |
| `m_axi_wready` | input | `1 位` | 存储侧 AXI：可接收写数据 | m_axi_wvalid && m_axi_wready 时于上升沿传输 |
| `m_axi_wdata` | output | `[BUS_WIDTH-1:0]` | 存储侧 AXI：待写入的总线数据 | m_axi_wvalid 有效时表示当前拍；m_axi_wvalid && m_axi_wready 时传输 |
| `m_axi_wstrb` | output | `[BUS_WIDTH/8-1:0]` | 存储侧 AXI：写数据逐字节使能 | m_axi_wvalid 有效时表示当前拍；m_axi_wvalid && m_axi_wready 时传输 |
| `m_axi_wlast` | output | `1 位` | 存储侧 AXI：当前写突发的最后一个数据拍 | m_axi_wvalid 有效时表示当前拍；m_axi_wvalid && m_axi_wready 时传输 |
| `m_axi_bvalid` | input | `1 位` | 存储侧 AXI：写响应有效 | m_axi_bvalid && m_axi_bready 时于上升沿传输 |
| `m_axi_bready` | output | `1 位` | 存储侧 AXI：可接收写响应 | m_axi_bvalid && m_axi_bready 时于上升沿传输 |
| `m_axi_bresp` | input | `[1:0]` | 存储侧 AXI：写响应状态码 | m_axi_bvalid 有效时表示当前拍；m_axi_bvalid && m_axi_bready 时传输 |
| `wr_slot` | output | `[((CACHE_BLOCKS <= 1) ? 1 : $clog2(CACHE_BLOCKS))-1:0]` | 解包结果写入的缓存槽号 | wr_valid 对应元素通道有效时使用；输出没有 ready |
| `wr_row` | output | `[$clog2(SIZE)-1:0]` | 解包结果在矩阵块内的行号 | wr_valid 对应元素通道有效时使用；输出没有 ready |
| `wr_col_base` | output | `[$clog2(SIZE)-1:0]` | 解包结果首通道在矩阵块内的列号 | wr_valid 对应元素通道有效时使用；输出没有 ready |
| `wr_data` | output | `signed [DATA_WIDTH-1:0]；数组 [BUS_WIDTH/8]` | 解包后写入缓存的有符号元素数组 | wr_valid 对应元素通道有效时使用；输出没有 ready |
| `wr_valid` | output | `1 位；数组 [BUS_WIDTH/8]` | 解包结果各通道的写入有效标记 | wr_valid 对应元素通道有效时使用；输出没有 ready |
| `wr_use_16bits` | output | `1 位` | 当前解包结果采用 16 位格式 | wr_valid 对应元素通道有效时使用；输出没有 ready |
| `rd_raw_data` | output | `[BUS_WIDTH-1:0]` | 块读取：未经元素解包的总线读取数据 | rd_raw_valid 为 1 时原始读取数据和位置有效 |
| `rd_raw_valid` | output | `1 位` | 块读取：原始总线读取数据有效 | rd_raw_valid 为 1 时原始读取数据和位置有效 |
| `rd_raw_row` | output | `[$clog2(SIZE)-1:0]` | 块读取：原始读取数据在块内的行号 | rd_raw_valid 为 1 时原始读取数据和位置有效 |
| `rd_raw_col_base` | output | `[$clog2(SIZE)-1:0]` | 块读取：原始读取数据在块内的起始列号 | rd_raw_valid 为 1 时原始读取数据和位置有效 |
| `rd_error` | output | `1 位` | 块读取：本次块传输出现响应或范围错误 | rd_done 有效时给出该完成命令的错误状态 |
| `wr_error` | output | `1 位` | 块写入：本次块传输出现响应或范围错误 | wr_done 有效时给出该完成命令的错误状态 |
