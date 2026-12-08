# axi_dual_block_dma

### `axi_dual_block_dma`

源码：[axi_dual_block_dma.sv](../../../rtl/npu/dma/block/axi_dual_block_dma.sv)。该模块组合线性块传输、图像展开前端、窗口队列以及 AXI 地址和写数据保护。图像功能取决于 `DATA_WIDTH`、`BUS_WIDTH`、`REG_WIDTH` 和 `IM2COL_SIZE` 的支持条件。

![双通道 DMA 读取连接](../figures/dma/dual-read-structure.png)

读取连接图源：[dual-read-structure.drawio](../figures/dma/dual-read-structure.drawio) · [SVG](../figures/dma/dual-read-structure.svg)。图示 `CONV_SUPPORTED=1` 时的路径：读地址经过缓冲和范围检查，读响应从范围检查器返回线性引擎；窗口描述符经过选择后送入前端，前端响应经过寄存后返回队列。`job_read_guard=0` 时，`m_axi_arvalid` 由 `guard_arvalid` 直接驱动，复用器的数据及就绪信号直通 A 路。当 `CONV_SUPPORTED=0` 时，线性读取直接连接外部接口。

![双通道 DMA 写入连接](../figures/dma/dual-write-structure.png)

写入连接图源：[dual-write-structure.drawio](../figures/dma/dual-write-structure.drawio) · [SVG](../figures/dma/dual-write-structure.svg)。写地址与响应通过 `AW / B` 连接，写数据经过写数据缓冲。

任务配置、块读取、块写入、窗口和 AXI 接口的各信号见下文的 `axi_dual_block_dma` 逐端口表。

配置握手只在读取通路排空后发生，配置周期不得同时提交读取命令。普通读取以 `rd_start && rd_start_ready && !abort` 接收。图像描述符在接收边沿保存，前端未就绪时保持待发送状态；图像输出的数据、位置、掩码和归属在同一个寄存边界保存。窗口响应受 `win_rsp_ready` 背压控制，最后一拍被接收后相应请求才可退出队列。图像命令完成与后台物理读取结束可能处于不同周期，`rd_busy` 还包含前端、保护器和复用器的活动状态。

线性写数据先通过 `dma_register_buffer`，再进入 `axi_write_page_guard`。支持图像配置时，线性读取地址经过另一个寄存缓冲和 `conv_axi_read_guard`，再与图像前端通过 `conv_axi_read_mux` 共用外部读接口。


## 逐端口参考

位宽保留 RTL 中的参数表达式；数组维度按声明列出。具体命令接收、复位和响应行为见本文件的模块说明。

### `axi_dual_block_dma` 端口
| 端口 | 方向 | 位宽或类型 | 功能 | 时序与使用条件 |
|---|---|---|---|---|
| `clk` | input | `1 位` | 工作时钟 | 上升沿触发 |
| `rst_n` | input | `1 位` | 低有效复位 | 低电平有效；主要状态采用异步复位 |
| `abort` | input | `1 位` | 中止当前传输并清空未完成命令状态 | 有效时抑制新命令并处理已接收事务 |
| `win_req_valid` | input | `1 位` | 有序窗口读取请求有效 | win_req_valid && win_req_ready 时于上升沿传输 |
| `win_req_ready` | output | `1 位` | 窗口队列可接收新请求 | win_req_valid && win_req_ready 时于上升沿传输 |
| `win_req_p0` | input | `[31:0]` | 窗口请求的起始空间位置 | win_req_valid && win_req_ready 时于上升沿传输 |
| `win_req_q0` | input | `[31:0]` | 窗口请求的累加维度起点 | win_req_valid && win_req_ready 时于上升沿传输 |
| `win_req_cols` | input | `[31:0]` | 窗口请求的有效列数 | win_req_valid && win_req_ready 时于上升沿传输 |
| `win_req_tag` | input | `[1:0]` | 窗口响应目的端标签 | win_req_valid && win_req_ready 时于上升沿传输 |
| `win_rsp_valid` | output | `1 位` | 窗口响应数据有效 | win_rsp_valid && win_rsp_ready 时于上升沿传输 |
| `win_rsp_ready` | input | `1 位` | 目的端可接收窗口响应 | win_rsp_valid && win_rsp_ready 时于上升沿传输 |
| `win_rsp_tag` | output | `[1:0]` | 窗口响应对应的目的端标签 | win_rsp_valid && win_rsp_ready 时于上升沿传输 |
| `win_rsp_col` | output | `[31:0]` | 当前窗口响应的起始列号 | win_rsp_valid && win_rsp_ready 时于上升沿传输 |
| `win_rsp_data` | output | `signed [15:0]；数组 [WINDOW_LANES]` | 当前窗口响应各通道的有符号元素 | win_rsp_valid && win_rsp_ready 时于上升沿传输 |
| `win_rsp_mask` | output | `[WINDOW_LANES-1:0]` | 窗口响应各通道的有效标记 | win_rsp_valid && win_rsp_ready 时于上升沿传输 |
| `win_rsp_last` | output | `1 位` | 当前窗口请求的最后一个响应拍 | win_rsp_valid && win_rsp_ready 时于上升沿传输 |
| `win_rsp_error` | output | `1 位` | 当前窗口请求发生读取错误 | win_rsp_valid && win_rsp_ready 时于上升沿传输 |
| `win_busy` | output | `1 位` | 窗口队列或窗口读取仍有未完成请求 | 窗口队列的寄存占用标志；存在未完成窗口时有效 |
| `conv_cfg_valid` | input | `1 位` | 卷积任务配置有效 | conv_cfg_valid && conv_cfg_ready 时于上升沿接收配置 |
| `conv_cfg_ready` | output | `1 位` | 所有读请求完成后可接收新任务配置 | conv_cfg_valid && conv_cfg_ready 时于上升沿接收配置 |
| `conv_enable` | input | `1 位` | 启用当前任务的图像展开读取 | conv_cfg_valid && conv_cfg_ready 时于上升沿接收配置 |
| `dma_range_enable` | input | `1 位` | 启用 DMA 地址范围检查 | conv_cfg_valid && conv_cfg_ready 时于上升沿接收配置 |
| `conv_cfg` | input | `conv_im2col_pkg::conv_cfg_t` | 图像尺寸、卷积核、步长及填充等任务参数 | conv_cfg_valid && conv_cfg_ready 时于上升沿接收配置 |
| `conv_sched_r` | input | `[31:0]` | 卷积调度的行复用块数 | conv_cfg_valid && conv_cfg_ready 时于上升沿接收配置 |
| `conv_sched_groups` | input | `[31:0]` | 卷积调度的分组总数 | conv_cfg_valid && conv_cfg_ready 时于上升沿接收配置 |
| `conv_range_base` | input | `[31:0]；数组 [4]` | 各允许访问区域的首字节地址 | conv_cfg_valid && conv_cfg_ready 时于上升沿接收配置 |
| `conv_range_end` | input | `[32:0]；数组 [4]` | 各允许访问区域的不包含末端地址 | conv_cfg_valid && conv_cfg_ready 时于上升沿接收配置 |
| `conv_error` | output | `1 位` | 图像展开读取出现配置或传输错误 | 组合状态输出 |
| `conv_busy` | output | `1 位` | 图像展开前端仍有活动请求 | 组合状态输出 |
| `rd_im2col` | input | `1 位` | 块读取：选择图像展开读取 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_wide_im2col` | input | `1 位` | 块读取：选择宽数据通道的图像展开读取 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_p0` | input | `[31:0]` | 块读取：逻辑矩阵块的起始行坐标 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_q0` | input | `[31:0]` | 块读取：逻辑矩阵块的累加维度起点 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_group` | input | `[31:0]` | 块读取：当前调度分组编号 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_start` | input | `1 位` | 块读取：启动本次块传输 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_tag` | input | `[RD_TAG_WIDTH-1:0]` | 读命令携带的客户端标签 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_start_ready` | output | `1 位` | 读命令队列可接收新命令 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_resource_ready` | output | `1 位` | 当前读命令所需资源可用，配置握手单独控制 | 通过组合逻辑检查读取资源是否可用；配置握手条件单独控制 |
| `rd_response_tag` | output | `[RD_TAG_WIDTH-1:0]` | 当前读取数据对应的客户端标签 | 与对应的有效读取数据同周期使用 |
| `rd_finish_tag` | output | `[RD_TAG_WIDTH-1:0]` | 当前完成事件对应的客户端标签 | rd_finish_beat 有效时标识完成的读命令 |
| `rd_linear_read_mode` | input | `1 位` | 块读取：启用逐行单拍读取模式 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_base_addr` | input | `[REG_WIDTH-1:0]` | 块读取：本次传输的首字节地址 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_row_stride` | input | `[REG_WIDTH-1:0]` | 块读取：相邻传输行的字节步长 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_rows_to_read` | input | `[REG_WIDTH-1:0]` | 块读取：本次块传输的行数 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_valid_cols` | input | `[REG_WIDTH-1:0]` | 块读取：每行实际有效的元素数 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_image_columns` | input | `[$clog2(IM2COL_SIZE+1)-1:0]` | 图像读取：上游同边沿保存的有效列数 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_burst_len_m1` | input | `[7:0]` | 块读取：每行突发传输拍数减一 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_slot_id` | input | `[((CACHE_BLOCKS <= 1) ? 1 : $clog2(CACHE_BLOCKS))-1:0]` | 块读取：读取结果写入的缓存槽号 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_use_16bits` | input | `1 位` | 块读取：输入元素采用 16 位格式 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_lhs_zp` | input | `signed [REG_WIDTH-1:0]` | 块读取：输入元素的有符号零点 | rd_start && rd_start_ready && !abort 时于上升沿接收读命令 |
| `rd_busy` | output | `1 位` | 块读取：块传输正在执行 | 组合状态输出 |
| `rd_done` | output | `1 位` | 块读取：本次块传输完成 | 线性读取结束后的寄存周期或图像命令输出排空后有效 |
| `rd_finish_beat` | output | `1 位` | 当前接收的数据结束一个读命令 | 线性读取的最后一次数据传输被接收时或图像命令完成时有效 |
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
| `wr_data` | output | `signed [DATA_WIDTH-1:0]；数组 [DATA_LANES]` | 解包后写入缓存的有符号元素数组 | wr_valid 对应元素通道有效时使用；输出没有 ready |
| `wr_valid` | output | `1 位；数组 [DATA_LANES]` | 解包结果各通道的写入有效标记 | wr_valid 对应元素通道有效时使用；输出没有 ready |
| `wr_use_16bits` | output | `1 位` | 当前解包结果采用 16 位格式 | wr_valid 对应元素通道有效时使用；输出没有 ready |
| `rd_raw_data` | output | `[BUS_WIDTH-1:0]` | 块读取：未经元素解包的总线读取数据 | rd_raw_valid 为 1 时原始读取数据和位置有效 |
| `rd_raw_valid` | output | `1 位` | 块读取：原始总线读取数据有效 | rd_raw_valid 为 1 时原始读取数据和位置有效 |
| `rd_raw_row` | output | `[$clog2(SIZE)-1:0]` | 块读取：原始读取数据在块内的行号 | rd_raw_valid 为 1 时原始读取数据和位置有效 |
| `rd_raw_col_base` | output | `[$clog2(SIZE)-1:0]` | 块读取：原始读取数据在块内的起始列号 | rd_raw_valid 为 1 时原始读取数据和位置有效 |
| `rd_error` | output | `1 位` | 块读取：本次块传输出现响应或范围错误 | rd_done 有效时给出该完成命令的错误状态 |
| `wr_error` | output | `1 位` | 块写入：本次块传输出现响应或范围错误 | wr_done 有效时给出该完成命令的错误状态 |
