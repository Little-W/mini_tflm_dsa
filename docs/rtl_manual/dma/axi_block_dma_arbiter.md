# axi_block_dma_arbiter

下文的 IA 表示输入激活数据，DW 表示向量引擎的深度卷积等读取请求；kernel、quant 和 bias 分别表示驻留操作数、量化参数和偏置的读取客户端。OA 表示输出数据。DMA 表示负责搬运数据的直接存储器访问模块。

### `axi_block_dma_arbiter`

源码：[axi_block_dma_arbiter.sv](../../../rtl/npu/dma/block/axi_block_dma_arbiter.sv)。此模块将输入激活、驻留操作数、偏置、量化参数以及向量读取客户端接入共享的 `axi_dual_block_dma`，并对输出激活和向量结果写入进行独立仲裁。

![DMA 写入客户端仲裁](../figures/dma/arbiter-write-flow.png)

图示写入客户端的选择、启动和完成过程。空闲时选择请求，`wr_owner_dw = dw_wr_req` 表示 DW 写入请求优先；选定后等待 `wr_dma_start`。启动前若 `local_abort` 有效或选定客户端撤销请求，且 `wr_dma_start` 无效，则释放当前选择。所有接口信号见下文端口表。可编辑图源为 [arbiter-write-flow.drawio](../figures/dma/arbiter-write-flow.drawio)，另提供 [SVG](../figures/dma/arbiter-write-flow.svg)。

读请求的选择次序为 DW、kernel、quant、bias、IA，窗口请求在普通客户端之后选择；可接收条件还包括各客户端在途数和总在途数限制。授予信息经寄存保存，已接收的命令另行寄存后交付 DMA；返回标签用于将数据和完成信号送回所属客户端。卷积任务中，IA 或 kernel 命令发生读取错误时不输出对应的成功完成信号。写入空闲时，`dw_wr_req` 优先于 `oa_req`，写入归属保持到 DMA 完成。读取与写入可以并行。


## 逐端口参考

位宽保留 RTL 中的参数表达式；数组维度按声明列出。具体命令接收、复位和响应行为见本文件的模块说明。

### `axi_block_dma_arbiter` 端口
| 端口 | 方向 | 位宽或类型 | 功能 | 时序与使用条件 |
|---|---|---|---|---|
| `clk` | input | `1 位` | 工作时钟 | 上升沿触发 |
| `rst_n` | input | `1 位` | 低有效复位 | 低电平有效；状态在时钟上升沿复位 |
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
| `ia_req` | input | `1 位` | 输入激活读取：请求共享 DMA 使用权 | 保持请求直至 ia_granted；未启动前可撤销 |
| `ia_granted` | output | `1 位` | 输入激活读取：共享 DMA 已授予当前请求 | ia_start && ia_granted 时于上升沿接收命令 |
| `ia_start` | input | `1 位` | 输入激活读取：启动本次块传输 | ia_start && ia_granted 时于上升沿接收命令 |
| `ia_im2col` | input | `1 位` | 输入激活读取：选择图像展开读取 | ia_start && ia_granted 时于上升沿接收字段 |
| `ia_p0` | input | `[31:0]` | 输入激活读取：逻辑矩阵块的起始行坐标 | ia_start && ia_granted 时于上升沿接收字段 |
| `ia_q0` | input | `[31:0]` | 输入激活读取：逻辑矩阵块的累加维度起点 | ia_start && ia_granted 时于上升沿接收字段 |
| `ia_group` | input | `[31:0]` | 输入激活读取：当前调度分组编号 | ia_start && ia_granted 时于上升沿接收字段 |
| `ia_linear_read_mode` | input | `1 位` | 输入激活读取：启用逐行单拍读取模式 | ia_start && ia_granted 时于上升沿接收字段 |
| `ia_base_addr` | input | `[REG_WIDTH-1:0]` | 输入激活读取：本次传输的首字节地址 | ia_start && ia_granted 时于上升沿接收字段 |
| `ia_row_stride` | input | `[REG_WIDTH-1:0]` | 输入激活读取：相邻传输行的字节步长 | ia_start && ia_granted 时于上升沿接收字段 |
| `ia_rows_to_read` | input | `[REG_WIDTH-1:0]` | 输入激活读取：本次块传输的行数 | ia_start && ia_granted 时于上升沿接收字段 |
| `ia_burst_len_m1` | input | `[7:0]` | 输入激活读取：每行突发传输拍数减一 | ia_start && ia_granted 时于上升沿接收字段 |
| `ia_slot_id` | input | `[((CACHE_BLOCKS <= 1) ? 1 : $clog2(CACHE_BLOCKS))-1:0]` | 输入激活读取：读取结果写入的缓存槽号 | ia_start && ia_granted 时于上升沿接收字段 |
| `ia_use_16bits` | input | `1 位` | 输入激活读取：输入元素采用 16 位格式 | ia_start && ia_granted 时于上升沿接收字段 |
| `ia_lhs_zp` | input | `signed [REG_WIDTH-1:0]` | 输入激活读取：输入元素的有符号零点 | ia_start && ia_granted 时于上升沿接收字段 |
| `ia_busy` | output | `1 位` | 输入激活读取：块传输正在执行 | 组合输出，表示该客户端仍有在途命令 |
| `ia_done` | output | `1 位` | 输入激活读取：本次块传输完成 | 对应 DMA 命令完成周期有效；归属由返回标签或写归属确定 |
| `ia_wr_slot` | output | `[((CACHE_BLOCKS <= 1) ? 1 : $clog2(CACHE_BLOCKS))-1:0]` | 输入激活读取：返回数据所属的缓存槽号 | ia_wr_valid 对应通道有效时使用；组合路由结果 |
| `ia_wr_row` | output | `[$clog2(SIZE)-1:0]` | 输入激活读取：返回数据在矩阵块内的行号 | ia_wr_valid 对应通道有效时使用；组合路由结果 |
| `ia_wr_col_base` | output | `[$clog2(SIZE)-1:0]` | 输入激活读取：返回数据首通道在矩阵块内的列号 | ia_wr_valid 对应通道有效时使用；组合路由结果 |
| `ia_wr_data` | output | `signed [DATA_WIDTH-1:0]；数组 [DATA_LANES]` | 输入激活读取：写入缓存的解包元素数组 | ia_wr_valid 对应通道有效时使用；组合路由结果 |
| `ia_wr_valid` | output | `1 位；数组 [DATA_LANES]` | 输入激活读取：解包元素各通道的写入有效标记 | ia_wr_valid 对应通道有效时使用；组合路由结果 |
| `ia_wide_im2col` | input | `1 位` | 输入激活读取：选择宽数据通道的图像展开读取 | IA 图像命令送入 DMA 时参与宽数据通道选择 |
| `ia_wr_use_16bits` | output | `1 位` | 输入激活读取：返回元素采用 16 位格式 | ia_wr_valid 对应通道有效时使用；组合路由结果 |
| `kernel_req` | input | `1 位` | 驻留操作数读取：请求共享 DMA 使用权 | 保持请求直至 kernel_granted；未启动前可撤销 |
| `kernel_granted` | output | `1 位` | 驻留操作数读取：共享 DMA 已授予当前请求 | kernel_start && kernel_granted 时于上升沿接收命令 |
| `kernel_start` | input | `1 位` | 驻留操作数读取：启动本次块传输 | kernel_start && kernel_granted 时于上升沿接收命令 |
| `kernel_im2col` | input | `1 位` | 驻留操作数读取：选择图像展开读取 | kernel_start && kernel_granted 时于上升沿接收字段 |
| `kernel_p0` | input | `[31:0]` | 驻留操作数读取：逻辑矩阵块的起始行坐标 | kernel_start && kernel_granted 时于上升沿接收字段 |
| `kernel_q0` | input | `[31:0]` | 驻留操作数读取：逻辑矩阵块的累加维度起点 | kernel_start && kernel_granted 时于上升沿接收字段 |
| `kernel_group` | input | `[31:0]` | 驻留操作数读取：当前调度分组编号 | kernel_start && kernel_granted 时于上升沿接收字段 |
| `kernel_linear_read_mode` | input | `1 位` | 驻留操作数读取：启用逐行单拍读取模式 | kernel_start && kernel_granted 时于上升沿接收字段 |
| `kernel_base_addr` | input | `[REG_WIDTH-1:0]` | 驻留操作数读取：本次传输的首字节地址 | kernel_start && kernel_granted 时于上升沿接收字段 |
| `kernel_row_stride` | input | `[REG_WIDTH-1:0]` | 驻留操作数读取：相邻传输行的字节步长 | kernel_start && kernel_granted 时于上升沿接收字段 |
| `kernel_rows_to_read` | input | `[REG_WIDTH-1:0]` | 驻留操作数读取：本次块传输的行数 | kernel_start && kernel_granted 时于上升沿接收字段 |
| `kernel_burst_len_m1` | input | `[7:0]` | 驻留操作数读取：每行突发传输拍数减一 | kernel_start && kernel_granted 时于上升沿接收字段 |
| `kernel_slot_id` | input | `1 位` | 驻留操作数读取：读取结果写入的缓存槽号 | kernel_start && kernel_granted 时于上升沿接收字段 |
| `kernel_use_16bits` | input | `1 位` | 驻留操作数读取：输入元素采用 16 位格式 | kernel_start && kernel_granted 时于上升沿接收字段 |
| `kernel_lhs_zp` | input | `signed [REG_WIDTH-1:0]` | 驻留操作数读取：输入元素的有符号零点 | kernel_start && kernel_granted 时于上升沿接收字段 |
| `kernel_busy` | output | `1 位` | 驻留操作数读取：块传输正在执行 | 组合输出，表示该客户端仍有在途命令 |
| `kernel_done` | output | `1 位` | 驻留操作数读取：本次块传输完成 | 对应 DMA 命令完成周期有效；归属由返回标签或写归属确定 |
| `kernel_wr_slot` | output | `1 位` | 驻留操作数读取：返回数据所属的缓存槽号 | kernel_wr_valid 对应通道有效时使用；组合路由结果 |
| `kernel_wr_row` | output | `[$clog2(SIZE)-1:0]` | 驻留操作数读取：返回数据在矩阵块内的行号 | kernel_wr_valid 对应通道有效时使用；组合路由结果 |
| `kernel_wr_col_base` | output | `[$clog2(SIZE)-1:0]` | 驻留操作数读取：返回数据首通道在矩阵块内的列号 | kernel_wr_valid 对应通道有效时使用；组合路由结果 |
| `kernel_wr_data` | output | `signed [KERNEL_WIDTH-1:0]；数组 [DATA_LANES]` | 驻留操作数读取：写入缓存的解包元素数组 | kernel_wr_valid 对应通道有效时使用；组合路由结果 |
| `kernel_wr_valid` | output | `1 位；数组 [DATA_LANES]` | 驻留操作数读取：解包元素各通道的写入有效标记 | kernel_wr_valid 对应通道有效时使用；组合路由结果 |
| `bias_req` | input | `1 位` | 偏置读取：请求共享 DMA 使用权 | 保持请求直至 bias_granted；未启动前可撤销 |
| `bias_granted` | output | `1 位` | 偏置读取：共享 DMA 已授予当前请求 | bias_start && bias_granted 时于上升沿接收命令 |
| `bias_start` | input | `1 位` | 偏置读取：启动本次块传输 | bias_start && bias_granted 时于上升沿接收命令 |
| `bias_linear_read_mode` | input | `1 位` | 偏置读取：启用逐行单拍读取模式 | bias_start && bias_granted 时于上升沿接收字段 |
| `bias_base_addr` | input | `[REG_WIDTH-1:0]` | 偏置读取：本次传输的首字节地址 | bias_start && bias_granted 时于上升沿接收字段 |
| `bias_row_stride` | input | `[REG_WIDTH-1:0]` | 偏置读取：相邻传输行的字节步长 | bias_start && bias_granted 时于上升沿接收字段 |
| `bias_rows_to_read` | input | `[REG_WIDTH-1:0]` | 偏置读取：本次块传输的行数 | bias_start && bias_granted 时于上升沿接收字段 |
| `bias_burst_len_m1` | input | `[7:0]` | 偏置读取：每行突发传输拍数减一 | bias_start && bias_granted 时于上升沿接收字段 |
| `bias_slot_id` | input | `1 位` | 偏置读取：读取结果写入的缓存槽号 | bias_start && bias_granted 时于上升沿接收字段 |
| `bias_use_16bits` | input | `1 位` | 偏置读取：输入元素采用 16 位格式 | bias_start && bias_granted 时于上升沿接收字段 |
| `bias_lhs_zp` | input | `signed [REG_WIDTH-1:0]` | 偏置读取：输入元素的有符号零点 | bias_start && bias_granted 时于上升沿接收字段 |
| `bias_busy` | output | `1 位` | 偏置读取：块传输正在执行 | 组合输出，表示该客户端仍有在途命令 |
| `bias_done` | output | `1 位` | 偏置读取：本次块传输完成 | 对应 DMA 命令完成周期有效；归属由返回标签或写归属确定 |
| `bias_wr_slot` | output | `1 位` | 偏置读取：返回数据所属的缓存槽号 | bias_wr_valid 对应通道有效时使用；组合路由结果 |
| `bias_wr_row` | output | `[$clog2(DMA_SIZE)-1:0]` | 偏置读取：返回数据在矩阵块内的行号 | bias_wr_valid 对应通道有效时使用；组合路由结果 |
| `bias_wr_col_base` | output | `[$clog2(DMA_SIZE)-1:0]` | 偏置读取：返回数据首通道在矩阵块内的列号 | bias_wr_valid 对应通道有效时使用；组合路由结果 |
| `bias_wr_data` | output | `signed [7:0]；数组 [BUS_WIDTH/8]` | 偏置读取：写入缓存的解包元素数组 | bias_wr_valid 对应通道有效时使用；组合路由结果 |
| `bias_wr_valid` | output | `1 位；数组 [BUS_WIDTH/8]` | 偏置读取：解包元素各通道的写入有效标记 | bias_wr_valid 对应通道有效时使用；组合路由结果 |
| `bias_wr_use_16bits` | output | `1 位` | 偏置读取：返回元素采用 16 位格式 | bias_wr_valid 对应通道有效时使用；组合路由结果 |
| `quant_req` | input | `1 位` | 量化参数读取：请求共享 DMA 使用权 | 保持请求直至 quant_granted；未启动前可撤销 |
| `quant_granted` | output | `1 位` | 量化参数读取：共享 DMA 已授予当前请求 | quant_start && quant_granted 时于上升沿接收命令 |
| `quant_start` | input | `1 位` | 量化参数读取：启动本次块传输 | quant_start && quant_granted 时于上升沿接收命令 |
| `quant_linear_read_mode` | input | `1 位` | 量化参数读取：启用逐行单拍读取模式 | quant_start && quant_granted 时于上升沿接收字段 |
| `quant_base_addr` | input | `[REG_WIDTH-1:0]` | 量化参数读取：本次传输的首字节地址 | quant_start && quant_granted 时于上升沿接收字段 |
| `quant_row_stride` | input | `[REG_WIDTH-1:0]` | 量化参数读取：相邻传输行的字节步长 | quant_start && quant_granted 时于上升沿接收字段 |
| `quant_rows_to_read` | input | `[REG_WIDTH-1:0]` | 量化参数读取：本次块传输的行数 | quant_start && quant_granted 时于上升沿接收字段 |
| `quant_burst_len_m1` | input | `[7:0]` | 量化参数读取：每行突发传输拍数减一 | quant_start && quant_granted 时于上升沿接收字段 |
| `quant_slot_id` | input | `1 位` | 量化参数读取：读取结果写入的缓存槽号 | quant_start && quant_granted 时于上升沿接收字段 |
| `quant_use_16bits` | input | `1 位` | 量化参数读取：输入元素采用 16 位格式 | quant_start && quant_granted 时于上升沿接收字段 |
| `quant_lhs_zp` | input | `signed [REG_WIDTH-1:0]` | 量化参数读取：输入元素的有符号零点 | quant_start && quant_granted 时于上升沿接收字段 |
| `quant_busy` | output | `1 位` | 量化参数读取：块传输正在执行 | 组合输出，表示该客户端仍有在途命令 |
| `quant_done` | output | `1 位` | 量化参数读取：本次块传输完成 | 对应 DMA 命令完成周期有效；归属由返回标签或写归属确定 |
| `quant_raw_data` | output | `[BUS_WIDTH-1:0]` | 量化参数读取：未经元素解包的总线读取数据 | quant_raw_valid 为 1 时原始数据有效 |
| `quant_raw_valid` | output | `1 位` | 量化参数读取：原始总线读取数据有效 | quant_raw_valid 为 1 时原始数据有效 |
| `dw_req` | input | `1 位` | 向量与窗口读取：请求共享 DMA 使用权 | 保持请求直至 dw_granted；未启动前可撤销 |
| `dw_granted` | output | `1 位` | 向量与窗口读取：共享 DMA 已授予当前请求 | dw_start && dw_granted 时于上升沿接收命令 |
| `dw_start` | input | `1 位` | 向量与窗口读取：启动本次块传输 | dw_start && dw_granted 时于上升沿接收命令 |
| `dw_im2col` | input | `1 位` | 向量与窗口读取：选择图像展开读取 | dw_start && dw_granted 时于上升沿接收字段 |
| `dw_p0` | input | `[31:0]` | 向量与窗口读取：逻辑矩阵块的起始行坐标 | dw_start && dw_granted 时于上升沿接收字段 |
| `dw_q0` | input | `[31:0]` | 向量与窗口读取：逻辑矩阵块的累加维度起点 | dw_start && dw_granted 时于上升沿接收字段 |
| `dw_group` | input | `[31:0]` | 向量与窗口读取：当前调度分组编号 | dw_start && dw_granted 时于上升沿接收字段 |
| `dw_linear_read_mode` | input | `1 位` | 向量与窗口读取：启用逐行单拍读取模式 | dw_start && dw_granted 时于上升沿接收字段 |
| `dw_base_addr` | input | `[REG_WIDTH-1:0]` | 向量与窗口读取：本次传输的首字节地址 | dw_start && dw_granted 时于上升沿接收字段 |
| `dw_row_stride` | input | `[REG_WIDTH-1:0]` | 向量与窗口读取：相邻传输行的字节步长 | dw_start && dw_granted 时于上升沿接收字段 |
| `dw_rows_to_read` | input | `[REG_WIDTH-1:0]` | 向量与窗口读取：本次块传输的行数 | dw_start && dw_granted 时于上升沿接收字段 |
| `dw_valid_cols` | input | `[REG_WIDTH-1:0]` | 向量与窗口读取：每行实际有效的元素数 | dw_start && dw_granted 时于上升沿接收字段 |
| `dw_burst_len_m1` | input | `[7:0]` | 向量与窗口读取：每行突发传输拍数减一 | dw_start && dw_granted 时于上升沿接收字段 |
| `dw_use_16bits` | input | `1 位` | 向量与窗口读取：输入元素采用 16 位格式 | dw_start && dw_granted 时于上升沿接收字段 |
| `dw_lhs_zp` | input | `signed [REG_WIDTH-1:0]` | 向量与窗口读取：输入元素的有符号零点 | dw_start && dw_granted 时于上升沿接收字段 |
| `dw_busy` | output | `1 位` | 向量与窗口读取：块传输正在执行 | 组合输出，表示该客户端仍有在途命令 |
| `dw_done` | output | `1 位` | 向量与窗口读取：本次块传输完成 | 对应 DMA 命令完成周期有效；归属由返回标签或写归属确定 |
| `dw_error` | output | `1 位` | 向量与窗口读取：本次块传输出现响应或范围错误 | 与 dw_done 同周期表示命令错误 |
| `dw_row` | output | `[$clog2(DMA_SIZE)-1:0]` | 窗口或向量读取数据的块内行号 | dw_valid 对应通道有效时使用；组合路由结果 |
| `dw_col_base` | output | `[$clog2(DMA_SIZE)-1:0]` | 窗口或向量读取数据的块内起始列号 | dw_valid 对应通道有效时使用；组合路由结果 |
| `dw_data` | output | `signed [DATA_WIDTH-1:0]；数组 [BUS_WIDTH/8]` | 窗口或向量读取返回的有符号元素数组 | dw_valid 对应通道有效时使用；组合路由结果 |
| `dw_valid` | output | `1 位；数组 [BUS_WIDTH/8]` | 窗口或向量读取各元素通道的有效标记 | dw_valid 对应通道有效时使用；组合路由结果 |
| `dw_raw_data` | output | `[BUS_WIDTH-1:0]` | 向量与窗口读取：未经元素解包的总线读取数据 | dw_raw_valid 为 1 时原始数据有效 |
| `dw_raw_valid` | output | `1 位` | 向量与窗口读取：原始总线读取数据有效 | dw_raw_valid 为 1 时原始数据有效 |
| `dw_wr_req` | input | `1 位` | 向量与窗口结果写入：请求共享 DMA 使用权 | 保持请求直至 dw_wr_granted；未启动前可撤销 |
| `dw_wr_granted` | output | `1 位` | 向量与窗口结果写入：共享 DMA 已授予当前请求 | dw_wr_start && dw_wr_granted 时于上升沿接收命令 |
| `dw_wr_start` | input | `1 位` | 向量与窗口结果写入：启动本次块传输 | dw_wr_start && dw_wr_granted 时于上升沿接收命令 |
| `dw_wr_base_addr` | input | `[REG_WIDTH-1:0]` | 向量与窗口结果写入：本次传输的首字节地址 | dw_wr_start && dw_wr_granted 时于上升沿接收字段 |
| `dw_wr_row_stride` | input | `[REG_WIDTH-1:0]` | 向量与窗口结果写入：相邻传输行的字节步长 | dw_wr_start && dw_wr_granted 时于上升沿接收字段 |
| `dw_wr_rows_to_write` | input | `[REG_WIDTH-1:0]` | 向量与窗口结果写入：本次写入的行数 | dw_wr_start && dw_wr_granted 时于上升沿接收字段 |
| `dw_wr_burst_len_m1` | input | `[7:0]` | 向量与窗口结果写入：每行突发传输拍数减一 | dw_wr_start && dw_wr_granted 时于上升沿接收字段 |
| `dw_src_wdata` | input | `[BUS_WIDTH-1:0]` | 向量与窗口读取：发送到写引擎的总线数据 | dw_src_wvalid && dw_src_wready 时于上升沿传输 |
| `dw_src_wmask` | input | `[BUS_WIDTH/8-1:0]` | 向量与窗口读取：发送到写引擎的逐字节使能 | dw_src_wvalid && dw_src_wready 时于上升沿传输 |
| `dw_src_wvalid` | input | `1 位` | 向量与窗口读取：待发送写数据有效 | dw_src_wvalid && dw_src_wready 时于上升沿传输 |
| `dw_src_wready` | output | `1 位` | 向量与窗口读取：写引擎可接收当前数据拍 | dw_src_wvalid && dw_src_wready 时于上升沿传输 |
| `dw_wr_busy` | output | `1 位` | 向量与窗口结果写入：块传输正在执行 | 组合输出，表示该客户端仍有在途命令 |
| `dw_wr_done` | output | `1 位` | 向量与窗口结果写入：本次块传输完成 | 对应 DMA 命令完成周期有效；归属由返回标签或写归属确定 |
| `dw_wr_error` | output | `1 位` | 向量与窗口结果写入：本次块传输出现响应或范围错误 | 与 dw_wr_done 同周期表示命令错误 |
| `oa_req` | input | `1 位` | 输出激活写入：请求共享 DMA 使用权 | 保持请求直至 oa_granted；未启动前可撤销 |
| `oa_granted` | output | `1 位` | 输出激活写入：共享 DMA 已授予当前请求 | oa_start && oa_granted 时于上升沿接收命令 |
| `oa_start` | input | `1 位` | 输出激活写入：启动本次块传输 | oa_start && oa_granted 时于上升沿接收命令 |
| `oa_base_addr` | input | `[REG_WIDTH-1:0]` | 输出激活写入：本次传输的首字节地址 | oa_start && oa_granted 时于上升沿接收字段 |
| `oa_row_stride` | input | `[REG_WIDTH-1:0]` | 输出激活写入：相邻传输行的字节步长 | oa_start && oa_granted 时于上升沿接收字段 |
| `oa_rows_to_read` | input | `[REG_WIDTH-1:0]` | 输出写回命令的行数 | oa_start && oa_granted 时于上升沿接收字段 |
| `oa_burst_len_m1` | input | `[7:0]` | 输出激活写入：每行突发传输拍数减一 | oa_start && oa_granted 时于上升沿接收字段 |
| `oa_src_wdata` | input | `[BUS_WIDTH-1:0]` | 输出激活写入：发送到写引擎的总线数据 | oa_src_wvalid && oa_src_wready 时于上升沿传输 |
| `oa_src_wmask` | input | `[BUS_WIDTH/8-1:0]` | 输出激活写入：发送到写引擎的逐字节使能 | oa_src_wvalid && oa_src_wready 时于上升沿传输 |
| `oa_src_wvalid` | input | `1 位` | 输出激活写入：待发送写数据有效 | oa_src_wvalid && oa_src_wready 时于上升沿传输 |
| `oa_src_wready` | output | `1 位` | 输出激活写入：写引擎可接收当前数据拍 | oa_src_wvalid && oa_src_wready 时于上升沿传输 |
| `oa_busy` | output | `1 位` | 输出激活写入：块传输正在执行 | 组合输出，表示该客户端仍有在途命令 |
| `oa_done` | output | `1 位` | 输出激活写入：本次块传输完成 | 对应 DMA 命令完成周期有效；归属由返回标签或写归属确定 |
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
| `idle` | output | `1 位` | 全部读取与写入请求已经完成 | 组合状态输出 |
| `bus_error` | output | `1 位` | 共享 DMA 检测到读写响应或访问范围错误 | 组合状态输出；bus_error 可按参数选择寄存输出 |
| `o_kernel_eligible` | output | `1 位` | 驻留操作数读命令满足接收条件；此结果尚未计入同周期的中止条件 | 组合状态输出 |
