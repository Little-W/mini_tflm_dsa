# `vector_engine`

[卷积模块总览](../conv.md)

## 功能与时序

向量引擎连接任务控制、地址计算、操作数存储、运算和结果写回，支持向量求和与极值计算、逐元素运算、量化加法、深度卷积、池化和 Softmax。主要实例包括 `u_control`、`u_address`、`u_operand_store`、`u_config_check`、`u_writeback`、生成数组中的 `u_pe`、`u_reduce_alu`、`u_scalar_multiplier`、`u_softmax`、`u_rounding` 和 `u_activation`。



任务完成信息使用 `done_valid && done_ready` 握手；结果数据使用 `src_wvalid && src_wready` 握手。窗口请求和响应分别使用各自的 `valid/ready` 对。任务完成前接收已经发出的存储响应。

## 逐信号接口

来源：`rtl/npu/conv/vector/vector_engine.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 向量引擎工作时钟 |
| `rst_n` | 输入 | `1` | 低有效异步复位 |
| `start` | 输入 | `1` | 提交新的向量任务 |
| `cfg` | 输入 | `$bits(vector_engine_pkg::vector_engine_cfg_t)` | 提交任务的完整运算配置 |
| `ready` | 输出 | `1` | 允许接收新任务 |
| `done_valid` | 输出 | `1` | 任务完成信息有效 |
| `done_ready` | 输入 | `1` | 接收任务完成信息 |
| `error` | 输出 | `[1:0]` | 任务完成时的错误分类 |
| `dma_cfg_valid` | 输出 | `1` | DMA 配置请求有效 |
| `dma_cfg_ready` | 输入 | `1` | DMA 已准备接收配置 |
| `dma_conv_enable` | 输出 | `1` | 启用卷积窗口读取 |
| `dma_range_enable` | 输出 | `1` | 启用地址范围检查 |
| `dma_conv_cfg` | 输出 | `$bits(conv_im2col_pkg::conv_cfg_t)` | 卷积窗口几何和地址配置 |
| `dma_range_base` | 输出 | `[31:0]；数组 [4]` | 四个可访问地址区间的起点 |
| `dma_range_end` | 输出 | `[32:0]；数组 [4]` | 四个可访问地址区间的扩展末端 |
| `win_req_valid` | 输出 | `1` | 窗口读取请求有效 |
| `win_req_ready` | 输入 | `1` | 窗口读取请求可接收 |
| `win_req_p0` | 输出 | `[31:0]` | 窗口请求的输出空间起点 |
| `win_req_q0` | 输出 | `[31:0]` | 窗口请求的累加位置起点 |
| `win_req_cols` | 输出 | `[31:0]` | 窗口请求的有效通道数量 |
| `win_req_tag` | 输出 | `[1:0]` | 窗口请求使用的输入存储编号 |
| `win_rsp_valid` | 输入 | `1` | 窗口响应数据有效 |
| `win_rsp_ready` | 输出 | `1` | 引擎允许接收窗口响应 |
| `win_rsp_tag` | 输入 | `[1:0]` | 窗口响应对应的输入存储编号 |
| `win_rsp_col` | 输入 | `[31:0]` | 窗口响应的起始列编号 |
| `win_rsp_data` | 输入 | `[15:0]；数组 [WINDOW_LANES]` | 并行返回的有符号输入元素 |
| `win_rsp_mask` | 输入 | `[WINDOW_LANES-1:0]` | 各返回通道的数据有效标志 |
| `win_rsp_last` | 输入 | `1` | 当前窗口请求的最后一次响应 |
| `win_rsp_error` | 输入 | `1` | 当前窗口请求发生读取错误 |
| `win_busy` | 输入 | `1` | 窗口读取模块仍有未完成请求 |
| `quant_req_valid` | 输出 | `1` | 共享量化请求有效 |
| `quant_req_ready` | 输入 | `1` | 共享量化流水允许接收请求 |
| `quant_req_tag` | 输出 | `1` | 共享量化结果存储编号 |
| `quant_req_accumulator` | 输出 | `[31:0]；数组 [TILE]` | 各通道待量化的累加结果 |
| `quant_req_multiplier` | 输出 | `[31:0]；数组 [TILE]` | 各通道的量化乘数 |
| `quant_req_right` | 输出 | `[5:0]；数组 [TILE]` | 各通道的量化右移位数 |
| `quant_req_mask` | 输出 | `[TILE-1:0]` | 本次共享量化的有效通道 |
| `quant_req_offset` | 输出 | `[31:0]` | 共享量化的输出零点偏移 |
| `quant_req_minimum` | 输出 | `[31:0]` | 共享量化的激活下限 |
| `quant_req_maximum` | 输出 | `[31:0]` | 共享量化的激活上限 |
| `quant_rsp_valid` | 输入 | `1` | 共享量化返回数据有效 |
| `quant_rsp_tag` | 输入 | `1` | 共享量化返回结果的存储编号 |
| `quant_rsp_data` | 输入 | `[7:0]；数组 [TILE]` | 共享量化返回的各通道字节 |
| `o_weight_read_en` | 输出 | `1` | 共享权重存储读取使能 |
| `o_weight_read_addr` | 输出 | `[SHARED_STORAGE_ADDR_WIDTH-1:0]` | 以十六字节为单位的权重读取地址 |
| `i_weight_read_valid` | 输入 | `1` | 共享权重读取返回有效 |
| `i_weight_read_data` | 输入 | `[127:0]` | 共享权重读取返回的数据 |
| `o_weight_write_en` | 输出 | `1` | 共享权重存储写入使能 |
| `o_weight_write_addr` | 输出 | `[SHARED_STORAGE_ADDR_WIDTH-1:0]` | 以十六字节为单位的权重写入地址 |
| `o_weight_write_data` | 输出 | `[127:0]` | 共享权重存储写入数据 |
| `o_weight_write_mask` | 输出 | `[15:0]` | 共享权重写入的逐字节有效掩码 |
| `o_ps_read_en` | 输出 | `1` | 共享累加存储读取使能 |
| `o_ps_read_addr` | 输出 | `[SHARED_STORAGE_ADDR_WIDTH-1:0]` | 以六十四字节为单位的累加读取地址 |
| `i_ps_read_valid` | 输入 | `1` | 共享累加读取返回有效 |
| `i_ps_read_data` | 输入 | `[511:0]` | 共享累加读取返回的数据 |
| `o_ps_write_en` | 输出 | `1` | 共享累加存储写入使能 |
| `o_ps_write_addr` | 输出 | `[SHARED_STORAGE_ADDR_WIDTH-1:0]` | 以六十四字节为单位的累加写入地址 |
| `o_ps_write_data` | 输出 | `[511:0]` | 共享累加存储写入数据 |
| `i_storage_error` | 输入 | `1` | 共享存储访问错误 |
| `rd_req` | 输出 | `1` | 申请 DMA 读取通道 |
| `rd_start` | 输出 | `1` | 启动已授权的 DMA 读取 |
| `rd_granted` | 输入 | `1` | DMA 读取通道已授权 |
| `rd_im2col` | 输出 | `1` | 本次 DMA 读取使用卷积窗口模式 |
| `rd_p0` | 输出 | `[31:0]` | 卷积读取的输出空间起点 |
| `rd_q0` | 输出 | `[31:0]` | 卷积读取的累加位置起点 |
| `rd_base_addr` | 输出 | `[31:0]` | 线性读取的字节起始地址 |
| `rd_row_stride` | 输出 | `[31:0]` | 相邻读取行的字节地址步长 |
| `rd_rows_to_read` | 输出 | `[31:0]` | 本次读取的行数 |
| `rd_valid_cols` | 输出 | `[31:0]` | 每行需要保留的有效列数 |
| `rd_burst_len_m1` | 输出 | `[7:0]` | 读取突发长度减一 |
| `rd_use_16bits` | 输出 | `1` | 输入元素采用十六位格式 |
| `rd_busy` | 输入 | `1` | DMA 读取仍在进行 |
| `rd_done` | 输入 | `1` | DMA 读取事务完成 |
| `rd_error` | 输入 | `1` | DMA 读取事务发生错误 |
| `rd_data` | 输入 | `[15:0]；数组 [BUS_WIDTH/8]` | DMA 返回的并行有符号元素 |
| `rd_valid` | 输入 | `1；数组 [BUS_WIDTH/8]` | 各 DMA 返回元素的有效标志 |
| `rd_col_base` | 输入 | `[$clog2(DMA_SIZE)-1:0]` | DMA 返回数据的起始列位置 |
| `rd_raw_data` | 输入 | `[BUS_WIDTH-1:0]` | DMA 返回的原始总线数据 |
| `rd_raw_valid` | 输入 | `1` | DMA 原始总线数据有效 |
| `wr_req` | 输出 | `1` | 申请 DMA 写入通道 |
| `wr_start` | 输出 | `1` | 启动已授权的 DMA 写入 |
| `wr_granted` | 输入 | `1` | DMA 写入通道已授权 |
| `wr_base_addr` | 输出 | `[31:0]` | 结果写入的字节起始地址 |
| `wr_row_stride` | 输出 | `[31:0]` | 相邻结果行的字节地址步长 |
| `wr_rows_to_write` | 输出 | `[31:0]` | 本次结果写入的行数 |
| `wr_burst_len_m1` | 输出 | `[7:0]` | 结果写入突发长度减一 |
| `src_wdata` | 输出 | `[BUS_WIDTH-1:0]` | 交给 DMA 的结果总线数据 |
| `src_wmask` | 输出 | `[BUS_WIDTH/8-1:0]` | 结果总线的逐字节写入掩码 |
| `src_wvalid` | 输出 | `1` | 结果总线数据有效 |
| `src_wready` | 输入 | `1` | DMA 允许接收结果数据 |
| `wr_busy` | 输入 | `1` | DMA 写入仍在进行 |
| `wr_done` | 输入 | `1` | DMA 写入事务完成 |
| `wr_error` | 输入 | `1` | DMA 写入事务发生错误 |
