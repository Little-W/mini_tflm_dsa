# 权重加载器：模块端口表

下文的 WS 表示权重驻留数据流，IS 表示输入驻留数据流，分别在计算阵列中保留权重和输入。DMA 表示负责数据搬运的直接存储器访问模块。

下列位宽按 RTL 声明给出。`1` 表示单比特，方括号中的范围为参数表达式；“数组维度”列表示非打包数组。带符号属性与输入、输出方向均以模块声明为准。

### `kernel_count_compare`

源文件：`rtl/npu/loaders/kernel/count/kernel_count_compare.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_lhs` | 输入 | `[p_width-1:0]` | — | 无符号 | 参与无符号大小比较的当前计数 |
| `i_rhs` | 输入 | `[p_width-1:0]` | — | 无符号 | 参与无符号大小比较的目标计数 |
| `o_ge` | 输出 | `1` | — | 无符号 | 当前计数大于或等于目标计数 |

### `kernel_count_increment`

源文件：`rtl/npu/loaders/kernel/count/kernel_count_increment.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_value` | 输入 | `[p_width-1:0]` | — | 无符号 | 需要递增的定宽计数值 |
| `o_next` | 输出 | `[p_width-1:0]` | — | 无符号 | 递增一后的定宽计数值 |

### `kernel_count_next_reaches`

源文件：`rtl/npu/loaders/kernel/count/kernel_count_next_reaches.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_value` | 输入 | `[p_width-1:0]` | — | 无符号 | 递增前的当前计数 |
| `i_limit` | 输入 | `[p_width-1:0]` | — | 无符号 | 需要检测的完成边界 |
| `o_reaches` | 输出 | `1` | — | 无符号 | 递增后的计数达到或超过边界 |

### `kernel_traversal_count`

源文件：`rtl/npu/loaders/kernel/count/kernel_traversal_count.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_column` | 输入 | `[p_width-1:0]` | — | 无符号 | 当前列位置 |
| `i_group` | 输入 | `[p_width-1:0]` | — | 无符号 | 当前分组计数 |
| `i_group_limit` | 输入 | `[p_width-1:0]` | — | 无符号 | 分组计数上界 |
| `i_repeat` | 输入 | `[p_width-1:0]` | — | 无符号 | 当前重复组计数 |
| `i_repeat_limit` | 输入 | `[p_width-1:0]` | — | 无符号 | 重复组计数上界 |
| `o_column_next` | 输出 | `[p_width-1:0]` | — | 无符号 | 定宽列位置加一 |
| `o_group_last` | 输出 | `1` | — | 无符号 | 分组计数加一达到或超过上界 |
| `o_repeat_last` | 输出 | `1` | — | 无符号 | 重复组计数加一达到或超过上界 |

### `kernel_burst_encode`

源文件：`rtl/npu/loaders/kernel/kernel_burst_encode.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_columns` | 输入 | `[p_width-1:0]` | — | 无符号 | 本次读取的有效元素列数 |
| `i_use16` | 输入 | `1` | — | 无符号 | 每个待读取元素占两个字节 |
| `i_tile_packed` | 输入 | `1` | — | 无符号 | 使用固定宽度的连续分块读取 |
| `o_length_m1` | 输出 | `[7:0]` | — | 无符号 | 每行 AXI 传输拍数减一的 8 位编码 |

### `kernel_candidate_equal`

源文件：`rtl/npu/loaders/kernel/kernel_candidate_equal.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_current` | 输入 | `[p_width-1:0]` | — | 无符号 | 当前装载候选的字段值 |
| `i_saved` | 输入 | `[p_width-1:0]` | — | 无符号 | 已保存候选的对应字段值 |
| `o_equal` | 输出 | `1` | — | 无符号 | 当前候选字段与已保存字段相同 |

### `kernel_column_position`

源文件：`rtl/npu/loaders/kernel/kernel_column_position.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_group` | 输入 | `[p_width-1:0]` | — | 无符号 | 当前列组索引 |
| `i_offset` | 输入 | `[p_width-1:0]` | — | 无符号 | 当前组内或装载偏移 |
| `i_base` | 输入 | `[p_width-1:0]` | — | 无符号 | 计算起始位置 |
| `o_position` | 输出 | `[p_width-1:0]` | — | 无符号 | 完整权重列位置 |

### `kernel_column_select4`

源文件：`rtl/npu/loaders/kernel/kernel_column_select4.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_select` | 输入 | `[1:0]` | — | 无符号 | 候选数据选择条件 |
| `i_data0` | 输入 | `[p_width-1:0]` | — | 无符号 | 索引为零的权重列数据 |
| `i_data1` | 输入 | `[p_width-1:0]` | — | 无符号 | 索引为一的权重列数据 |
| `i_data2` | 输入 | `[p_width-1:0]` | — | 无符号 | 索引为二的权重列数据 |
| `i_data3` | 输入 | `[p_width-1:0]` | — | 无符号 | 索引为三的权重列数据 |
| `o_data` | 输出 | `[p_width-1:0]` | — | 无符号 | 选择后的输出数据 |

### `kernel_completion_check`

源文件：`rtl/npu/loaders/kernel/kernel_completion_check.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_pending_loads` | 输入 | `[1:0]` | — | 无符号 | 已发出而尚未完成加载的分块数量 |
| `i_pending_sends` | 输入 | `[1:0]` | — | 无符号 | 已发出而尚未完成发送的分块数量 |
| `i_issued_zero` | 输入 | `1` | — | 无符号 | 完整发出计数为零 |
| `i_issued_one` | 输入 | `1` | — | 无符号 | 完整发出计数为一 |
| `i_all_loads_done` | 输入 | `1` | — | 无符号 | 先前周期已经完成全部加载 |
| `i_all_loads_issued` | 输入 | `1` | — | 无符号 | 全部加载请求已经发出 |
| `i_load_done` | 输入 | `1` | — | 无符号 | 本周期完成一个分块加载 |
| `o_complete` | 输出 | `1` | — | 无符号 | 本周期发送结束后已经覆盖全部加载结果 |

### `kernel_group_step`

源文件：`rtl/npu/loaders/kernel/kernel_group_step.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_step` | 输入 | `[p_width-1:0]` | — | 无符号 | 每个权重列组的地址步长 |
| `i_reuse` | 输入 | `[p_count_width-1:0]` | — | 无符号 | 权重列组复用次数 |
| `o_product` | 输出 | `[p_width-1:0]` | — | 无符号 | 列组步长与复用次数之积 |

### `kernel_loader`

源文件：`rtl/npu/loaders/kernel/kernel_loader.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `clk` | 输入 | `1` | — | 无符号 | 权重装载、预取和发送控制的工作时钟 |
| `rst_n` | 输入 | `1` | — | 无符号 | 低有效异步复位 |
| `init_cfg` | 输入 | `1` | — | 无符号 | 接收新任务配置并初始化当前装载请求 |
| `cfg_command_mode` | 输入 | `1` | — | 无符号 | 启用按命令确认需求和后台预取的管理方式 |
| `cache_flush` | 输入 | `1` | — | 无符号 | 清空缓存槽位并撤销当前预取和传输上下文 |
| `prefetch_valid` | 输入 | `1` | — | 无符号 | 待检查的预取分块描述符有效 |
| `prefetch_base_addr` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 预取分块的外部存储起始字节地址 |
| `prefetch_p0` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 预取分块的列位置或图像输出位置起点 |
| `prefetch_q0` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 预取分块的累加维度起点 |
| `prefetch_rows` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 预取 DMA 需要读取的行数 |
| `prefetch_valid_cols` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 预取 DMA 每行参与累加的有效元素数 |
| `prefetch_idle` | 输出 | `1` | — | 无符号 | 后台处理空闲且本周期没有接受装载授予 |
| `cfg_im2col` | 输入 | `1` | — | 无符号 | 输入驻留卷积通过同一矩阵装载器读取图像展开得到的输入分块；当前矩阵装载通过图像展开前端产生输入数据 |
| `cfg_tile_packed` | 输入 | `1` | — | 无符号 | 外部矩阵按完整分块连续存放 |
| `cfg_p0_base` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 图像展开输出位置的全局起点 |
| `cfg_q0_base` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 图像展开累加位置的全局起点 |
| `load_weight_req` | 输出 | `1` | — | 无符号 | 请求取得权重或图像展开数据的装载资源 |
| `load_weight_granted` | 输入 | `1` | — | 无符号 | 当前装载请求取得资源授予 |
| `send_weight_trigger` | 输入 | `1` | — | 无符号 | 请求将已准备分块发送到计算阵列 |
| `k` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 流式维度长度，WS 对应输出行数，IS 对应输出列数 |
| `n` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前装载矩阵的累加维度长度 |
| `m` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 驻留维度长度，WS 对应输出列数，IS 对应输出行数 |
| `rhs_base` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前装载矩阵的外部存储首地址 |
| `rhs_row_stride_b` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 相邻 DMA 行起点之间的字节跨度 |
| `rhs_zp` | 输入 | `[REG_WIDTH-1:0]` | — | 有符号 | 当前驻留操作数的量化偏移，配置接收后传递给 DMA 描述符 |
| `use_16bits` | 输入 | `1` | — | 无符号 | DMA 按十六位元素读取矩阵 |
| `ia_reuse_num` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 一个流式操作数复用组包含的分块数 |
| `w_reuse_num` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 一个驻留操作数复用组包含的分块数 |
| `row_groups` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 流式维度的分块组数，WS 对应输出行，IS 对应输出列 |
| `row_tail_tiles` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 最后一个流式维度分组的有效分块数 |
| `col_groups` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 驻留维度的分块组数，WS 对应输出列，IS 对应输出行 |
| `col_tail_tiles` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 最后一个驻留维度分组的有效分块数 |
| `ext_dma_start` | 输出 | `1` | — | 无符号 | 启动已取得授予的外部读取传输 |
| `ext_dma_is_write` | 输出 | `1` | — | 无符号 | DMA 方向标志，本模块固定为读取 |
| `ext_dma_linear_read_mode` | 输出 | `1` | — | 无符号 | DMA 连续线性读取标志，本模块使用逐行读取 |
| `ext_dma_im2col` | 输出 | `1` | — | 无符号 | 当前 DMA 请求采用图像展开读取 |
| `ext_dma_p0` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前 DMA 分块的列位置或图像输出位置起点 |
| `ext_dma_q0` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前 DMA 分块的累加维度起点 |
| `ext_dma_group` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前 DMA 分块所属的流式维度复用组编号 |
| `ext_dma_base_addr` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前 DMA 读取的起始字节地址 |
| `ext_dma_row_stride` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前 DMA 相邻行起点之间的字节跨度 |
| `ext_dma_rows_to_read` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前 DMA 需要读取的行数 |
| `ext_dma_burst_len_m1` | 输出 | `[7:0]` | — | 无符号 | 当前 DMA 每行传输的总线拍数减一 |
| `ext_dma_slot_id` | 输出 | `1` | — | 无符号 | 当前 DMA 返回数据应写入的逻辑槽号 |
| `ext_dma_use_16bits` | 输出 | `1` | — | 无符号 | 当前 DMA 读取十六位元素 |
| `ext_dma_lhs_zp` | 输出 | `[REG_WIDTH-1:0]` | — | 有符号 | 当前 DMA 描述符的有符号量化偏移，供读取路径处理返回元素 |
| `ext_dma_busy` | 输入 | `1` | — | 无符号 | 外部 DMA 仍在执行传输 |
| `ext_dma_done` | 输入 | `1` | — | 无符号 | 外部 DMA 当前读取传输完成 |
| `ext_dma_wr_slot` | 输入 | `1` | — | 无符号 | DMA 返回数据对应的逻辑槽号 |
| `ext_dma_wr_row` | 输入 | `[$clog2(SIZE)-1:0]` | — | 无符号 | DMA 返回数据的分块内行索引 |
| `ext_dma_wr_col_base` | 输入 | `[$clog2(SIZE)-1:0]` | — | 无符号 | DMA 返回数据在当前行内的起始元素索引 |
| `ext_dma_wr_data` | 输入 | `[DATA_WIDTH-1:0]` | `[DMA_LANES]` | 有符号 | DMA 返回各通道的有符号矩阵元素 |
| `ext_dma_wr_valid` | 输入 | `1` | `[DMA_LANES]` | 无符号 | DMA 返回各通道的数据有效标志 |
| `weight_sending_done` | 输出 | `1` | — | 无符号 | 当前分块向计算阵列发送完成 |
| `load_weight_done` | 输出 | `1` | — | 无符号 | 当前需求分块通过 DMA 返回或缓存命中完成装载 |
| `store_weight_req` | 输出 | `1` | — | 无符号 | 当前权重向量需要写入计算阵列 |
| `weight_out` | 输出 | `[DATA_WIDTH-1:0]` | `[SIZE]` | 有符号 | 按计算阵列输入顺序排列的权重向量 |
| `weight_data_valid` | 输出 | `1` | — | 无符号 | 队首需求分块已准备好，可接受发送触发 |
| `o_prefetch_quiescent` | 输出 | `1` | — | 无符号 | 后台状态独立于当前授予，供顶层在末级合并同周期中止；后台预取、传输及返回槽位均已空闲 |
| `o_admission_request` | 输出 | `1` | — | 无符号 | 供任务接收在后台空闲条件下判断当前需求请求；用于任务接收判断的当前需求装载请求 |

### `kernel_loader_buffer`

源文件：`rtl/npu/loaders/kernel/kernel_loader_buffer.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `clk` | 输入 | `1` | — | 无符号 | 权重存储及槽位控制的工作时钟 |
| `rst_n` | 输入 | `1` | — | 无符号 | 低有效同步复位 |
| `cache_flush` | 输入 | `1` | — | 无符号 | 同步清空槽位占用和发送状态 |
| `discard_head` | 输入 | `1` | — | 无符号 | 请求释放队首已装载分块 |
| `load_start` | 输入 | `1` | — | 无符号 | 请求预留下一逻辑槽位用于装载 |
| `load_slot_id` | 输出 | `1` | — | 无符号 | 当前可用于装载的逻辑槽号 |
| `row_valid` | 输入 | `1` | — | 无符号 | 输入的一整行权重数据有效 |
| `row_slot` | 输入 | `1` | — | 无符号 | 输入行所属的逻辑槽号 |
| `row_idx` | 输入 | `[$clog2(SIZE)-1:0]` | — | 无符号 | 输入行在分块内的行索引 |
| `row_data` | 输入 | `[DATA_WIDTH-1:0]` | `[SIZE]` | 有符号 | 输入行中各列的有符号权重元素 |
| `load_done` | 输入 | `1` | — | 无符号 | 当前装载分块的全部行已经返回 |
| `done_slot` | 输入 | `1` | — | 无符号 | 装载完成的逻辑槽号 |
| `send_start` | 输入 | `1` | — | 无符号 | 请求发送队首已装载分块 |
| `load_ready` | 输出 | `1` | — | 无符号 | 下一装载槽位空闲，可接受装载请求 |
| `load_commit` | 输出 | `1` | — | 无符号 | 装载完成信息已经写入槽位状态 |
| `load_commit_slot` | 输出 | `1` | — | 无符号 | 本周期完成装载登记的逻辑槽号 |
| `discard_ready` | 输出 | `1` | — | 无符号 | 队首分块已装载且当前可被释放 |
| `weight_data_valid` | 输出 | `1` | — | 无符号 | 队首分块可启动发送 |
| `weight_sending_done` | 输出 | `1` | — | 无符号 | 当前分块的最后一组权重已经输出 |
| `store_weight_req` | 输出 | `1` | — | 无符号 | 本周期输出的权重需要写入计算阵列 |
| `weight_out` | 输出 | `[DATA_WIDTH-1:0]` | `[SIZE]` | 有符号 | 按阵列对角输入顺序排列的权重向量 |

### `kernel_loader_ctrl`

源文件：`rtl/npu/loaders/kernel/kernel_loader_ctrl.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `clk` | 输入 | `1` | — | 无符号 | 分块调度与地址控制的工作时钟 |
| `rst_n` | 输入 | `1` | — | 无符号 | 低有效异步复位 |
| `clear` | 输入 | `1` | — | 无符号 | 清除当前分块调度和装载状态 |
| `cfg_valid` | 输入 | `1` | — | 无符号 | 新任务的装载配置有效 |
| `cfg_k` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 流式维度长度，WS 对应输出行数，IS 对应输出列数 |
| `cfg_n` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 装载矩阵的累加维度长度 |
| `cfg_m` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 驻留维度长度，WS 对应输出列数，IS 对应输出行数 |
| `cfg_rhs_base` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 装载矩阵的外部存储首地址 |
| `cfg_rhs_row_stride_b` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 相邻 DMA 行起点之间的字节跨度 |
| `cfg_rhs_zp` | 输入 | `[REG_WIDTH-1:0]` | — | 有符号 | 已保存的驻留操作数量化偏移，直接传递至 `dma_rhs_zp` |
| `cfg_use_16bits` | 输入 | `1` | — | 无符号 | 按十六位元素计算地址和传输跨度 |
| `cfg_tile_packed` | 输入 | `1` | — | 无符号 | 外部矩阵按完整分块连续存放 |
| `cfg_ia_reuse_num` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 一个流式操作数复用组包含的分块数 |
| `cfg_w_reuse_num` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 一个驻留操作数复用组包含的分块数 |
| `cfg_row_groups` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 流式维度的分块组数，WS 对应输出行，IS 对应输出列 |
| `cfg_row_tail_tiles` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 最后一个流式维度分组的有效分块数 |
| `cfg_col_groups` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 驻留维度的分块组数，WS 对应输出列，IS 对应输出行 |
| `cfg_col_tail_tiles` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 最后一个驻留维度分组的有效分块数 |
| `load_weight_granted` | 输入 | `1` | — | 无符号 | 当前装载请求取得资源授予 |
| `send_weight_trigger` | 输入 | `1` | — | 无符号 | 外部请求启动队首权重发送 |
| `buf_weight_data_valid` | 输入 | `1` | — | 无符号 | 权重缓冲区已有可发送分块 |
| `buf_weight_sending_done` | 输入 | `1` | — | 无符号 | 权重缓冲区完成当前分块发送 |
| `buf_load_ready` | 输入 | `1` | — | 无符号 | 权重缓冲区可接受下一分块装载 |
| `load_done` | 输入 | `1` | — | 无符号 | 当前需求分块装载完成 |
| `load_weight_req` | 输出 | `1` | — | 无符号 | 当前调度项请求装载权重 |
| `dma_start` | 输出 | `1` | — | 无符号 | 当前装载请求被授予并启动 DMA |
| `dma_p0` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前分块的列位置或图像输出位置起点 |
| `dma_q0` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前分块的累加维度起点 |
| `dma_group` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前 DMA 分块所属的流式维度复用组编号 |
| `dma_tile_base_addr` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前分块的 DMA 起始字节地址 |
| `o_column_group_base` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前列复用组的起始元素位置 |
| `o_column_group_offset` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前分块相对列复用组的元素偏移 |
| `o_address_group_base` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前列复用组的起始字节地址 |
| `o_address_row_offset` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前累加维度行分块的字节地址偏移 |
| `o_address_column_offset` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前列分块在复用组内的字节地址偏移 |
| `o_descriptor_update` | 输出 | `1` | — | 无符号 | 当前边沿需要更新分块描述符 |
| `dma_rows_to_read` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前 DMA 需要读取的矩阵列数或图像位置数 |
| `dma_row_stride_b` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前 DMA 相邻行起点之间的字节跨度 |
| `dma_rhs_zp` | 输出 | `[REG_WIDTH-1:0]` | — | 有符号 | 当前 DMA 描述符的量化偏移，取自 `cfg_rhs_zp` |
| `buf_load_start` | 输出 | `1` | — | 无符号 | 通知权重缓冲区预留装载槽位 |
| `buf_send_start` | 输出 | `1` | — | 无符号 | 通知权重缓冲区开始发送队首分块 |
| `dma_valid_cols` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前 DMA 每行参与累加的有效元素数 |
| `ctrl_all_done` | 输出 | `1` | — | 无符号 | 当前任务的装载和发送调度全部完成 |
| `tile_row_dbg` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前装载分块的累加维度行索引 |
| `tile_col_dbg` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前装载分块的输出列索引 |
| `repeat_dbg` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前装载分块所属的流式维度复用组编号 |

### `kernel_request_idle`

源文件：`rtl/npu/loaders/kernel/kernel_request_idle.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_request` | 输入 | `1` | — | 无符号 | 当前客户端请求一次装载 |
| `i_granted` | 输入 | `1` | — | 无符号 | 共享 DMA 已授予当前请求 |
| `i_quiescent` | 输入 | `1` | — | 无符号 | 此前没有活动装载事务 |
| `o_start` | 输出 | `1` | — | 无符号 | 请求与授予同时成立的启动事件 |
| `o_idle` | 输出 | `1` | — | 无符号 | 当前没有活动事务且未接收新请求 |
