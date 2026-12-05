# 偏置加载器：模块端口表

下列位宽按 RTL 声明给出。`1` 表示单比特，方括号中的范围为参数表达式；“数组维度”列表示非打包数组。带符号属性与输入、输出方向均以模块声明为准。

### `bias_bank_readiness`

源文件：`rtl/npu/loaders/bias/bias_bank_readiness.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_bank_block` | 输入 | `[1:0] [p_block_width-1:0]` | — | 无符号 | 两个偏置存储体的起始块索引 |
| `i_current_block` | 输入 | `[p_block_width-1:0]` | — | 无符号 | 当前执行分组的起始块索引 |
| `i_cache_block` | 输入 | `[p_block_width-1:0]` | — | 无符号 | 向量缓存内偏置块相对存储体的索引 |
| `i_resident` | 输入 | `[1:0]` | — | 无符号 | 两个存储体分别覆盖当前请求范围 |
| `i_cache_valid` | 输入 | `1` | — | 无符号 | 向量缓存已保存完整偏置数据 |
| `i_cache_bank` | 输入 | `1` | — | 无符号 | 向量缓存数据所属的存储体 |
| `i_active_bank` | 输入 | `1` | — | 无符号 | 当前执行选择的偏置存储体 |
| `i_is_mode` | 输入 | `1` | — | 无符号 | 当前采用输入驻留模式的标量读取 |
| `o_cache_hit` | 输出 | `1` | — | 无符号 | 当前执行存储体的向量缓存命中 |
| `o_bias_valid` | 输出 | `1` | — | 无符号 | 当前执行所需偏置已经准备完成 |

### `bias_loader`

源文件：`rtl/npu/loaders/bias/bias_loader.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `clk` | 输入 | `1` | — | 无符号 | 工作时钟 |
| `rst_n` | 输入 | `1` | — | 无符号 | 低有效复位 |
| `init_cfg` | 输入 | `1` | — | 无符号 | 接收任务参数并初始化当前模块 |
| `bias_base` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 偏置数组的首字节地址，零表示不使用偏置 |
| `k` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 输出矩阵行数；当前模块内部未使用 |
| `m` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 输出矩阵列数 |
| `bias_step_blocks` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 每次偏置切换前进的偏置块数 |
| `bias_switch` | 输入 | `1` | — | 无符号 | 切换到下一偏置分组 |
| `bias_sleep` | 输入 | `1` | — | 无符号 | 上层提供的偏置睡眠标志；当前模块内部未使用 |
| `bias_last_loop` | 输入 | `1` | — | 无符号 | 当前任务已进入最后一个偏置复用循环 |
| `load_bias_req` | 输出 | `1` | — | 无符号 | 请求共享 DMA 装载偏置分组 |
| `load_bias_granted` | 输入 | `1` | — | 无符号 | 偏置装载请求已获得共享 DMA 授予 |
| `bias_valid` | 输出 | `1` | — | 无符号 | 当前存储体覆盖请求范围，且向量模式下所需向量缓存已经就绪 |
| `bias_group_valid` | 输出 | `1` | — | 无符号 | 当前整组偏置已驻留并可读取 |
| `load_bias_done` | 输出 | `1` | — | 无符号 | 当前偏置分组装载完成 |
| `is_mode` | 输入 | `1` | — | 无符号 | 偏置采用输入驻留数据流的读取方式 |
| `group_read_start` | 输入 | `1` | — | 无符号 | 启动整组偏置的按索引读取 |
| `group_read_idx` | 输入 | `[$clog2(GROUP_BLOCKS_MAX * SIZE)-1:0]` | — | 无符号 | 待读取偏置在当前分组内的元素索引 |
| `data_out` | 输出 | `[DATA_WIDTH-1:0]` | `[SIZE]` | 有符号 | 提供给阵列的并行有符号偏置向量 |
| `group_data_scalar` | 输出 | `[DATA_WIDTH-1:0]` | — | 有符号 | 按分组索引同步读出的单个偏置值 |
| `ext_dma_start` | 输出 | `1` | — | 无符号 | 共享 DMA 接口：启动本次块传输 |
| `ext_dma_is_write` | 输出 | `1` | — | 无符号 | DMA 方向，固定为 0，表示读取 |
| `ext_dma_linear_read_mode` | 输出 | `1` | — | 无符号 | DMA 线性读取模式选择，固定为 0 |
| `ext_dma_base_addr` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 共享 DMA 接口：本次传输的首字节地址 |
| `ext_dma_row_stride` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 共享 DMA 接口：相邻传输行的字节步长 |
| `ext_dma_rows_to_read` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 共享 DMA 接口：本次块传输的行数 |
| `ext_dma_burst_len_m1` | 输出 | `[7:0]` | — | 无符号 | 共享 DMA 接口：每行突发传输拍数减一 |
| `ext_dma_slot_id` | 输出 | `1` | — | 无符号 | 共享 DMA 接口：读取结果写入的缓存槽号 |
| `ext_dma_use_16bits` | 输出 | `1` | — | 无符号 | DMA 16 位元素模式选择，固定为 0 |
| `ext_dma_lhs_zp` | 输出 | `[REG_WIDTH-1:0]` | — | 有符号 | DMA 数据零点，固定为 0 |
| `ext_dma_busy` | 输入 | `1` | — | 无符号 | DMA 忙状态，传入控制器；当前控制器未使用此信号 |
| `ext_dma_done` | 输入 | `1` | — | 无符号 | 共享 DMA 接口：本次块传输完成 |
| `ext_dma_wr_slot` | 输入 | `1` | — | 无符号 | 返回数据所属槽号；当前写入选择使用控制器的装载存储体 |
| `ext_dma_wr_row` | 输入 | `[$clog2(SIZE * (DATA_WIDTH / 8))-1:0]` | — | 无符号 | 共享 DMA 接口：返回数据在矩阵块内的行号 |
| `ext_dma_wr_col_base` | 输入 | `[$clog2(SIZE * (DATA_WIDTH / 8))-1:0]` | — | 无符号 | 共享 DMA 接口：返回数据首通道在矩阵块内的列号 |
| `ext_dma_wr_data` | 输入 | `[7:0]` | `[BUS_WIDTH/8]` | 有符号 | 共享 DMA 接口：写入缓存的解包元素数组 |
| `ext_dma_wr_valid` | 输入 | `1` | `[BUS_WIDTH/8]` | 无符号 | 共享 DMA 接口：解包元素各通道的写入有效标记 |
| `ext_dma_wr_use_16bits` | 输入 | `1` | — | 无符号 | 返回元素的 16 位格式标志；当前偏置缓冲写入未使用 |

### `bias_loader_buffer`

源文件：`rtl/npu/loaders/bias/bias_loader_buffer.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `clk` | 输入 | `1` | — | 无符号 | 偏置存储与读取控制的工作时钟 |
| `rst_n` | 输入 | `1` | — | 无符号 | 低有效异步复位 |
| `init_cfg` | 输入 | `1` | — | 无符号 | 清除两组偏置的驻留状态并初始化读取上下文 |
| `load_start` | 输入 | `1` | — | 无符号 | 开始向指定存储体装载一组偏置 |
| `load_bank` | 输入 | `1` | — | 无符号 | 当前装载使用的存储体编号 |
| `load_block_idx` | 输入 | `[COUNT_WIDTH-1:0]` | — | 无符号 | 当前装载范围的起始偏置块索引 |
| `load_blocks_count` | 输入 | `[COUNT_WIDTH-1:0]` | — | 无符号 | 当前装载范围包含的偏置块数 |
| `group_blocks_needed` | 输入 | `[COUNT_WIDTH-1:0]` | — | 无符号 | 当前请求需要连续驻留的偏置块数 |
| `load_word_valid` | 输入 | `1` | `[BUS_WIDTH/8]` | 无符号 | DMA 返回各字节通道的写入有效标志 |
| `load_word_row` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | DMA 返回数据所属的偏置块行号 |
| `load_word_col_base` | 输入 | `[$clog2(SIZE * (DATA_WIDTH / 8))-1:0]` | — | 无符号 | DMA 返回数据在当前偏置行内的起始字节位置 |
| `load_word_data` | 输入 | `[DMA_DATA_WIDTH-1:0]` | `[BUS_WIDTH/8]` | 有符号 | DMA 返回各通道的偏置字节数据 |
| `load_done` | 输入 | `1` | — | 无符号 | 当前偏置装载传输完成 |
| `active_bank` | 输入 | `1` | — | 无符号 | 当前执行使用的偏置存储体编号 |
| `current_block_idx` | 输入 | `[COUNT_WIDTH-1:0]` | — | 无符号 | 当前执行分组的起始偏置块索引 |
| `i_current_block_idx_nxt` | 输入 | `[COUNT_WIDTH-1:0]` | — | 无符号 | 下一周期当前分组的起始偏置块索引 |
| `i_group_blocks_needed_nxt` | 输入 | `[COUNT_WIDTH-1:0]` | — | 无符号 | 下一周期当前分组需要驻留的偏置块数 |
| `is_mode` | 输入 | `1` | — | 无符号 | 选择输入驻留模式的逐行标量偏置读取 |
| `group_read_start` | 输入 | `1` | — | 无符号 | 保存当前分组的标量读取基址和存储体 |
| `group_read_idx` | 输入 | `[$clog2(GROUP_BLOCKS_MAX * SIZE)-1:0]` | — | 无符号 | 当前分组内的标量偏置元素索引 |
| `bias_valid` | 输出 | `1` | — | 无符号 | 当前执行所需偏置已经驻留且读取结果可用 |
| `load_block_valid` | 输出 | `1` | — | 无符号 | 待装载的完整偏置范围已经驻留 |
| `load_block_bank` | 输出 | `1` | — | 无符号 | 已驻留装载范围所在的存储体编号 |
| `data_out` | 输出 | `[DATA_WIDTH-1:0]` | `[SIZE]` | 有符号 | 权重驻留模式下当前块的偏置向量 |
| `group_data_scalar` | 输出 | `[DATA_WIDTH-1:0]` | — | 有符号 | 输入驻留模式下同步读出的标量偏置 |

### `bias_loader_ctrl`

源文件：`rtl/npu/loaders/bias/bias_loader_ctrl.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `clk` | 输入 | `1` | — | 无符号 | 工作时钟 |
| `rst_n` | 输入 | `1` | — | 无符号 | 低有效复位 |
| `init_cfg` | 输入 | `1` | — | 无符号 | 接收任务参数并初始化当前模块 |
| `bias_base` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 偏置数组的首字节地址，零表示不使用偏置 |
| `m` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 输出矩阵列数 |
| `bias_step_blocks` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 每次偏置切换前进的偏置块数 |
| `bias_switch` | 输入 | `1` | — | 无符号 | 切换到下一偏置分组 |
| `bias_last_loop` | 输入 | `1` | — | 无符号 | 当前任务已进入最后一个偏置复用循环 |
| `load_bias_req` | 输出 | `1` | — | 无符号 | 请求共享 DMA 装载偏置分组 |
| `load_bias_granted` | 输入 | `1` | — | 无符号 | 偏置装载请求已获得共享 DMA 授予 |
| `dma_busy` | 输入 | `1` | — | 无符号 | DMA 忙状态；当前控制器未使用此信号 |
| `dma_done` | 输入 | `1` | — | 无符号 | DMA 接口：本次块传输完成 |
| `load_block_valid` | 输入 | `1` | — | 无符号 | 请求的完整偏置范围已在某个存储体中驻留 |
| `load_block_bank` | 输入 | `1` | — | 无符号 | 已驻留请求范围的存储体编号 |
| `dma_start` | 输出 | `1` | — | 无符号 | DMA 接口：启动本次块传输 |
| `dma_base_addr` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | DMA 接口：本次传输的首字节地址 |
| `dma_rows_to_read` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | DMA 接口：本次块传输的行数 |
| `dma_burst_len_m1` | 输出 | `[7:0]` | — | 无符号 | DMA 接口：每行突发传输拍数减一 |
| `dma_row_offset` | 输出 | `[COUNT_WIDTH-1:0]` | — | 无符号 | 当前 DMA 数据在目标偏置分组内的行偏移 |
| `load_group_done` | 输出 | `1` | — | 无符号 | 目标偏置分组的全部块装载完成 |
| `load_bank` | 输出 | `1` | — | 无符号 | 当前 DMA 装载写入的偏置存储体 |
| `current_block_idx` | 输出 | `[COUNT_WIDTH-1:0]` | — | 无符号 | 当前正在使用的偏置分组起始块编号 |
| `load_block_idx` | 输出 | `[COUNT_WIDTH-1:0]` | — | 无符号 | 当前正在装载的偏置块编号 |
| `group_blocks_needed` | 输出 | `[COUNT_WIDTH-1:0]` | — | 无符号 | 当前偏置分组实际需要的块数 |
| `o_current_block_idx_nxt` | 输出 | `[COUNT_WIDTH-1:0]` | — | 无符号 | 偏置分组切换后的起始块编号 |
| `o_group_blocks_needed_nxt` | 输出 | `[COUNT_WIDTH-1:0]` | — | 无符号 | 下一偏置分组实际需要的块数 |
| `load_blocks_count` | 输出 | `[COUNT_WIDTH-1:0]` | — | 无符号 | 本次装载窗口计划读取的偏置块数，上限为 `GROUP_BLOCKS_MAX` |
| `active_bank` | 输出 | `1` | — | 无符号 | 当前供阵列读取的偏置存储体 |
| `switch_pending` | 输出 | `1` | — | 无符号 | 等待目标偏置分组就绪的切换请求 |

### `bias_read_enable_select`

源文件：`rtl/npu/loaders/bias/bias_read_enable_select.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_enable` | 输入 | `1` | — | 无符号 | 当前周期请求同步读取偏置数据 |
| `i_write` | 输入 | `1` | — | 无符号 | 当前周期存在实际被接受的存储写入 |
| `i_scalar_next` | 输入 | `1` | — | 无符号 | 当前读取采用已保存分组的后续标量地址 |
| `i_scalar_collision` | 输入 | `1` | — | 无符号 | 后续标量字地址与写入地址相同 |
| `i_other_collision` | 输入 | `1` | — | 无符号 | 其他已选读取分支与写入地址相同 |
| `o_enable` | 输出 | `1` | — | 无符号 | 检查同一周期的访问冲突后，允许实际执行读取 |

### `bias_request_end_compare`

源文件：`rtl/npu/loaders/bias/bias_request_end_compare.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_base` | 输入 | `[p_count_width-1:0]` | — | 无符号 | 计算起始位置 |
| `i_count` | 输入 | `[p_count_width-1:0]` | — | 无符号 | 本次请求包含的元素数量 |
| `i_end` | 输入 | `[((p_count_width < 1) ? 1 : p_count_width):0]` | — | 无符号 | 已驻留数据范围的结束位置 |
| `o_outside` | 输出 | `1` | — | 无符号 | 请求或通道超出有效范围 |

### `bias_resident_qualify`

源文件：`rtl/npu/loaders/bias/bias_resident_qualify.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_clear` | 输入 | `1` | — | 无符号 | 清除当前驻留数据有效状态 |
| `i_loaded` | 输入 | `1` | — | 无符号 | 当前驻留数据已装载完成 |
| `i_below_start` | 输入 | `1` | — | 无符号 | 请求起点低于驻留范围起点 |
| `i_above_end` | 输入 | `1` | — | 无符号 | 请求末端高于驻留范围终点 |
| `o_valid` | 输出 | `1` | — | 无符号 | 已装载且完整覆盖请求范围，并且未被清除时为 1 |

### `bias_scalar_word_match`

源文件：`rtl/npu/loaders/bias/bias_scalar_word_match.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_base` | 输入 | `[p_sum_width-1:0]` | — | 无符号 | 已保存偏置分组的标量元素基址 |
| `i_index` | 输入 | `[p_sum_width-1:0]` | — | 无符号 | 分组内的标量元素索引 |
| `i_word_address` | 输入 | `[p_address_width-1:0]` | — | 无符号 | 待比较的物理写入字地址 |
| `o_equal` | 输出 | `1` | — | 无符号 | 模加结果所在的物理数据字与写入地址相同 |
