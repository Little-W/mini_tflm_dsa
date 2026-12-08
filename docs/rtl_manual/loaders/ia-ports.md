# 输入激活加载器：模块端口表

下文的 WS 表示权重驻留数据流，IS 表示输入驻留数据流，分别在计算阵列中保留权重和输入。DMA 表示负责数据搬运的直接存储器访问模块。

下列位宽按 RTL 声明给出。`1` 表示单比特，方括号中的范围为参数表达式；“数组维度”列表示非打包数组。带符号属性与输入、输出方向均以模块声明为准。

### `ia_ordered_coordinate`

源文件：`rtl/npu/loaders/ia/coordinate/ia_ordered_coordinate.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_update` | 输入 | `1` | — | 无符号 | 接收新的坐标基址 |
| `i_p_base` | 输入 | `[p_width-1:0]` | — | 无符号 | 当前 P 坐标基址 |
| `i_q_base` | 输入 | `[p_width-1:0]` | — | 无符号 | 当前 Q 坐标基址 |
| `i_p_next_base` | 输入 | `[p_width-1:0]` | — | 无符号 | 新的 P 坐标基址 |
| `i_q_next_base` | 输入 | `[p_width-1:0]` | — | 无符号 | 新的 Q 坐标基址 |
| `i_p_offset` | 输入 | `[p_width-1:0]` | — | 无符号 | P 坐标请求偏移 |
| `i_q_offset` | 输入 | `[p_width-1:0]` | — | 无符号 | Q 坐标请求偏移 |
| `i_p_target` | 输入 | `[p_width-p_low_width-1:0]` | — | 无符号 | P 坐标目标分块索引 |
| `o_p_match` | 输出 | `1` | — | 无符号 | 当前 P 坐标与目标分块相同 |
| `o_update_match` | 输出 | `[1:0]` | — | 无符号 | 配置更新前后 P、Q 分块相同的结果，位 0 对应 P，位 1 对应 Q |

### `ia_ordered_coordinate_equal`

源文件：`rtl/npu/loaders/ia/coordinate/ia_ordered_coordinate_equal.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_a` | 输入 | `[p_width-1:0]` | — | 无符号 | 待比较坐标加法的第一个操作数 |
| `i_b` | 输入 | `[p_width-1:0]` | — | 无符号 | 待比较坐标加法的第二个操作数 |
| `i_target` | 输入 | `[p_width-p_low_width-1:0]` | — | 无符号 | 坐标和去掉低位后的目标值 |
| `o_equal` | 输出 | `1` | — | 无符号 | 坐标和的高位与目标值相同 |

### `ia_ordered_coordinate_same`

源文件：`rtl/npu/loaders/ia/coordinate/ia_ordered_coordinate_same.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_base_a` | 输入 | `[p_width-1:0]` | — | 无符号 | 第一组坐标的基值 |
| `i_base_b` | 输入 | `[p_width-1:0]` | — | 无符号 | 第二组坐标的基值 |
| `i_offset` | 输入 | `[p_width-1:0]` | — | 无符号 | 两组坐标共用的偏移量 |
| `o_equal` | 输出 | `1` | — | 无符号 | 两个坐标和去掉低位后相同 |

### `ia_ordered_coordinate_update`

源文件：`rtl/npu/loaders/ia/coordinate/ia_ordered_coordinate_update.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_update` | 输入 | `1` | — | 无符号 | 本周期接收新的坐标基值 |
| `i_base` | 输入 | `[p_width-1:0]` | — | 无符号 | 当前保存的坐标基值 |
| `i_next_base` | 输入 | `[p_width-1:0]` | — | 无符号 | 配置提供的新坐标基值 |
| `i_offset` | 输入 | `[p_width-1:0]` | — | 无符号 | 两个坐标共同使用的请求偏移量 |
| `o_equal` | 输出 | `1` | — | 无符号 | 接收配置前后的坐标属于同一个分块 |

### `ia_address_add`

源文件：`rtl/npu/loaders/ia/ia_address_add.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_base` | 输入 | `[p_width-1:0]` | — | 无符号 | 本次地址更新的基地址 |
| `i_step` | 输入 | `[p_width-1:0]` | — | 无符号 | 本次地址更新的字节步长 |
| `o_address` | 输出 | `[p_width-1:0]` | — | 无符号 | 基地址加步长后的定宽模地址 |

### `ia_buffer_wrapper`

源文件：`rtl/npu/loaders/ia/ia_buffer_wrapper.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `clk` | 输入 | `1` | — | 无符号 | 工作时钟 |
| `rst_n` | 输入 | `1` | — | 无符号 | 低有效复位 |
| `wr_en` | 输入 | `1` | — | 无符号 | 使能输入缓存写入 |
| `wr_addr` | 输入 | `[ADDR_WIDTH-1:0]` | — | 无符号 | 当前写入的输入缓存地址 |
| `wr_data` | 输入 | `[DATA_WIDTH-1:0]` | — | 无符号 | 写入输入缓存的数据字 |
| `wr_mask` | 输入 | `[DATA_WIDTH/8-1:0]` | — | 无符号 | 字节写使能 |
| `rd_en` | 输入 | `1` | — | 无符号 | 使能输入缓存同步读取 |
| `rd_addr` | 输入 | `[ADDR_WIDTH-1:0]` | — | 无符号 | 当前读取的输入缓存地址 |
| `rd_data` | 输出 | `[DATA_WIDTH-1:0]` | — | 无符号 | 输入缓存最近一次有效读取结果 |

### `ia_burst_decrement`

源文件：`rtl/npu/loaders/ia/ia_burst_decrement.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_beats` | 输入 | `[p_width-1:0]` | — | 无符号 | 当前行需要传输的数据拍数 |
| `o_length` | 输出 | `[7:0]` | — | 无符号 | 八位突发拍数减一字段 |

### `ia_completion_select`

源文件：`rtl/npu/loaders/ia/ia_completion_select.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_events` | 输入 | `[1:0]` | — | 无符号 | 高位为当前分组退休事件，低位为矩阵块装载完成事件 |
| `i_ready` | 输入 | `[3:0] [1:0]` | — | 无符号 | 四种事件组合下的数据有效和分组发送就绪条件 |
| `o_ready` | 输出 | `[1:0]` | — | 无符号 | 选定的数据有效标志和分组发送就绪标志 |

### `ia_data_ready_select`

源文件：`rtl/npu/loaders/ia/ia_data_ready_select.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `i_eligible` | 输入 | `1` | — | 无符号 | 下一控制状态允许输入分组发送 |
| `i_clear_output` | 输入 | `1` | — | 无符号 | 空闲或初始化状态清除输入发送状态 |
| `i_output_active` | 输入 | `1` | — | 无符号 | 当前输入分组正在输出 |
| `i_send_trigger` | 输入 | `1` | — | 无符号 | 本周期启动输入分组发送 |
| `i_current_valid` | 输入 | `1` | — | 无符号 | 当前保存的输入数据有效标志 |
| `i_output_done` | 输入 | `1` | — | 无符号 | 当前输入分组输出完成 |
| `o_data_valid` | 输出 | `1` | — | 无符号 | 下一周期控制状态及输出活动允许提供输入数据 |

### `ia_loader`

源文件：`rtl/npu/loaders/ia/ia_loader.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `clk` | 输入 | `1` | — | 无符号 | 工作时钟 |
| `rst_n` | 输入 | `1` | — | 无符号 | 低有效复位 |
| `init_cfg` | 输入 | `1` | — | 无符号 | 接收任务参数并初始化当前模块 |
| `cfg_im2col` | 输入 | `1` | — | 无符号 | 由共享 DMA 从原图像生成输入矩阵块 |
| `cfg_tile_packed` | 输入 | `1` | — | 无符号 | 输入矩阵使用连续分块布局 |
| `cfg_compact` | 输入 | `1` | — | 无符号 | 在输入存储中紧凑保存 8 位元素 |
| `cfg_compact_offset` | 输入 | `[REG_WIDTH-1:0]` | — | 有符号 | 紧凑 8 位数据恢复为阵列元素时加入的有符号偏移 |
| `cfg_cache_blocks` | 输入 | `[31:0]` | — | 无符号 | 当前任务可使用的物理输入缓存块数 |
| `cfg_preserve_cache` | 输入 | `1` | — | 无符号 | 保留可供当前配置复用的已完成缓存内容 |
| `cache_flush` | 输入 | `1` | — | 无符号 | 清除已保存输入块的有效状态 |
| `cfg_p0_base` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前帧在完整逻辑矩阵中的起始行坐标 |
| `cfg_q0_base` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前帧在完整累加维度中的起始坐标 |
| `cfg_cache_slot_base` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前帧对应的物理输入缓存起始槽号 |
| `cfg_prefetch_enable` | 输入 | `1` | — | 无符号 | 允许提前装载下一输入分组 |
| `cfg_global_reduction` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 完整任务的累加维度长度，用于分块地址和末段限制 |
| `prefetch_idle` | 输出 | `1` | — | 无符号 | 输入预取状态已空闲，可接收后续任务配置 |
| `load_ia_req` | 输出 | `1` | — | 无符号 | 请求输入块 DMA 装载 |
| `load_ia_granted` | 输入 | `1` | — | 无符号 | 输入块 DMA 装载请求已获授予 |
| `send_ia_trigger` | 输入 | `1` | — | 无符号 | 启动已就绪输入分组的行输出 |
| `k` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 流式维度长度，WS 对应输出行数，IS 对应输出列数 |
| `n` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 矩阵乘法的累加维度长度 |
| `m` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 驻留维度长度，WS 对应输出列数，IS 对应输出行数 |
| `lhs_base` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 左操作数矩阵的首字节地址 |
| `lhs_row_stride_b` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 左操作数相邻行的字节步长 |
| `lhs_zp` | 输入 | `[REG_WIDTH-1:0]` | — | 有符号 | 左操作数的有符号量化零点 |
| `use_16bits` | 输入 | `1` | — | 无符号 | 左操作数采用 16 位有符号格式 |
| `bias_by_row_mode` | 输入 | `1` | — | 无符号 | 偏置按当前流式矩阵的行号选择 |
| `bias_at_end` | 输入 | `1` | — | 无符号 | 在最后一次累加后加入偏置 |
| `ia_reuse_num` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 一个流式操作数复用组包含的分块数；R |
| `w_reuse_num` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 一个驻留操作数复用组包含的分块数；W |
| `row_groups` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 流式维度的分块组数，WS 对应输出行，IS 对应输出列 |
| `row_tail_tiles` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 最后一个流式维度分组的有效分块数 |
| `col_groups` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 驻留维度的分块组数，WS 对应输出列，IS 对应输出行 |
| `col_tail_tiles` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 最后一个驻留维度分组的有效分块数 |
| `ext_dma_start` | 输出 | `1` | — | 无符号 | 共享 DMA 接口：启动本次块传输 |
| `ext_dma_is_write` | 输出 | `1` | — | 无符号 | DMA 方向，固定为 0，表示读取 |
| `ext_dma_linear_read_mode` | 输出 | `1` | — | 无符号 | DMA 线性读取模式选择，固定为 0 |
| `ext_dma_im2col` | 输出 | `1` | — | 无符号 | 共享 DMA 接口：选择图像展开读取 |
| `ext_dma_p0` | 输出 | `[           REG_WIDTH-1:0]` | — | 无符号 | 共享 DMA 接口：逻辑矩阵块的起始行坐标 |
| `ext_dma_q0` | 输出 | `[           REG_WIDTH-1:0]` | — | 无符号 | 共享 DMA 接口：逻辑矩阵块的累加维度起点 |
| `ext_dma_group` | 输出 | `[           REG_WIDTH-1:0]` | — | 无符号 | 当前 DMA 分块所属的流式维度复用组编号 |
| `ext_dma_base_addr` | 输出 | `[           REG_WIDTH-1:0]` | — | 无符号 | 共享 DMA 接口：本次传输的首字节地址 |
| `ext_dma_row_stride` | 输出 | `[           REG_WIDTH-1:0]` | — | 无符号 | 共享 DMA 接口：相邻传输行的字节步长 |
| `ext_dma_rows_to_read` | 输出 | `[           REG_WIDTH-1:0]` | — | 无符号 | 共享 DMA 接口：本次块传输的行数 |
| `ext_dma_burst_len_m1` | 输出 | `[                     7:0]` | — | 无符号 | 共享 DMA 接口：每行突发传输拍数减一 |
| `ext_dma_slot_id` | 输出 | `[((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0]` | — | 无符号 | 共享 DMA 接口：读取结果写入的缓存槽号 |
| `ext_dma_use_16bits` | 输出 | `1` | — | 无符号 | 共享 DMA 接口：输入元素采用 16 位格式 |
| `ext_dma_lhs_zp` | 输出 | `[           REG_WIDTH-1:0]` | — | 有符号 | 共享 DMA 接口：输入元素的有符号零点 |
| `ext_dma_busy` | 输入 | `1` | — | 无符号 | 共享 DMA 接口：块传输正在执行 |
| `ext_dma_done` | 输入 | `1` | — | 无符号 | 共享 DMA 接口：本次块传输完成 |
| `ext_dma_wr_slot` | 输入 | `[((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0]` | — | 无符号 | 共享 DMA 接口：返回数据所属的缓存槽号 |
| `ext_dma_wr_row` | 输入 | `[        $clog2(SIZE)-1:0]` | — | 无符号 | 共享 DMA 接口：返回数据在矩阵块内的行号 |
| `ext_dma_wr_col_base` | 输入 | `[        $clog2(SIZE)-1:0]` | — | 无符号 | 共享 DMA 接口：返回数据首通道在矩阵块内的列号 |
| `ext_dma_wr_data` | 输入 | `[          DATA_WIDTH-1:0]` | `[DMA_LANES]` | 有符号 | 共享 DMA 接口：写入缓存的解包元素数组 |
| `ext_dma_wr_valid` | 输入 | `1` | `[DMA_LANES]` | 无符号 | 共享 DMA 接口：解包元素各通道的写入有效标记 |
| `ext_dma_wr_use_16bits` | 输入 | `1` | — | 无符号 | 共享 DMA 接口：返回元素采用 16 位格式 |
| `ram_port_wr_en` | 输出 | `[1:0]` | — | 无符号 | 两个输入存储端口的写使能 |
| `ram_port_wr_addr` | 输出 | `[RAM_WORD_ADDR_WIDTH-1:0]` | `[0:1]` | 无符号 | 两个输入存储端口的写字地址 |
| `ram_port_wr_data` | 输出 | `[127:0]` | `[0:1]` | 无符号 | 两个输入存储端口的各 128 位写数据 |
| `ram_port_wr_mask` | 输出 | `[15:0]` | `[0:1]` | 无符号 | 两个输入存储端口的逐字节写使能 |
| `ram_shared_wr_data` | 输出 | `[127:0]` | — | 无符号 | 共享物理存储块预选的 128 位写数据 |
| `ram_port_rd_en` | 输出 | `[1:0]` | — | 无符号 | 两个输入存储端口的读使能 |
| `ram_port_rd_addr` | 输出 | `[RAM_WORD_ADDR_WIDTH-1:0]` | `[0:1]` | 无符号 | 两个输入存储端口的读字地址 |
| `ram_port_rd_data` | 输入 | `[127:0]` | `[0:1]` | 无符号 | 两个输入存储端口同步返回的 128 位数据 |
| `ia_out` | 输出 | `[DATA_WIDTH-1:0]` | `[SIZE]` | 有符号 | 发送到脉动阵列的完整输入行 |
| `ia_row_valid` | 输出 | `1` | — | 无符号 | 当前完整输入行有效 |
| `ia_is_init_data` | 输出 | `1` | — | 无符号 | 当前有效行属于部分和初始化阶段 |
| `ia_calc_done` | 输出 | `1` | — | 无符号 | 当前有效行完成最终累加 |
| `ia_tile_start` | 输出 | `1` | — | 无符号 | 提前两个周期指示单 tile 首行 |
| `ia_sending_done` | 输出 | `1` | — | 无符号 | 当前输入分组的全部行发送完成 |
| `ia_data_valid` | 输出 | `1` | — | 无符号 | 当前输入分组已经就绪，可启动发送 |
| `ps_frame_rows` | 输出 | `[31:0]` | — | 无符号 | 当前部分和帧的有效行数 |
| `ps_frame_id` | 输出 | `[31:0]` | — | 无符号 | 当前部分和帧的槽号 |
| `ps_frame_init` | 输出 | `1` | — | 无符号 | 当前帧处于首次累加，初始化部分和 |
| `ps_frame_final` | 输出 | `1` | — | 无符号 | 当前帧处于最终累加，生成输出 |
| `ia_output_pending` | 输出 | `1` | — | 无符号 | 直接输出控制器的 `cache_l1_calc_done`，表示当前组处于最后一个累加分块 |
| `bias_sleep` | 输出 | `1` | — | 无符号 | 当前输入组无需读取初始化偏置 |
| `bias_load_sleep` | 输出 | `1` | — | 无符号 | 当前任务阶段暂停偏置装载 |
| `bias_switch` | 输出 | `1` | — | 无符号 | 切换当前偏置分组 |
| `bias_last_loop` | 输出 | `1` | — | 无符号 | 当前偏置分组进入最后一次复用 |
| `ia_l1_switch` | 输出 | `1` | — | 无符号 | 当前输入复用分组边界切换 |

### `ia_loader_cache_mgr`

源文件：`rtl/npu/loaders/ia/ia_loader_cache_mgr.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `clk` | 输入 | `1` | — | 无符号 | 工作时钟 |
| `rst_n` | 输入 | `1` | — | 无符号 | 低有效复位 |
| `compact_mode` | 输入 | `1` | — | 无符号 | 输入缓存采用 8 位紧凑存储 |
| `compact_offset` | 输入 | `[DATA_WIDTH-1:0]` | — | 有符号 | 紧凑 8 位数据读出后恢复的有符号偏移 |
| `cfg_cache_blocks` | 输入 | `[31:0]` | — | 无符号 | 当前任务可使用的物理输入缓存块数 |
| `cfg_slot_mask` | 输入 | `[((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0]` | — | 无符号 | 预先计算的有效缓存槽号掩码 |
| `slot_base` | 输入 | `[((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0]` | — | 无符号 | 当前帧对应的物理输入缓存起始槽号 |
| `ram_port_wr_en` | 输出 | `[1:0]` | — | 无符号 | 两个输入存储端口的写使能 |
| `ram_port_wr_addr` | 输出 | `[RAM_WORD_ADDR_WIDTH-1:0]` | `[0:1]` | 无符号 | 两个输入存储端口的写字地址 |
| `ram_port_wr_data` | 输出 | `[127:0]` | `[0:1]` | 无符号 | 两个输入存储端口的各 128 位写数据 |
| `ram_port_wr_mask` | 输出 | `[15:0]` | `[0:1]` | 无符号 | 两个输入存储端口的逐字节写使能 |
| `ram_shared_wr_data` | 输出 | `[127:0]` | — | 无符号 | 共享物理存储块预选的 128 位写数据 |
| `ram_port_rd_en` | 输出 | `[1:0]` | — | 无符号 | 两个输入存储端口的读使能 |
| `ram_port_rd_addr` | 输出 | `[RAM_WORD_ADDR_WIDTH-1:0]` | `[0:1]` | 无符号 | 两个输入存储端口的读字地址 |
| `ram_port_rd_data` | 输入 | `[127:0]` | `[0:1]` | 无符号 | 两个输入存储端口同步返回的 128 位数据 |
| `wr_slot` | 输入 | `[((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0]` | — | 无符号 | DMA 返回数据写入的缓存槽号 |
| `wr_row` | 输入 | `[$clog2(SIZE)-1:0]` | — | 无符号 | DMA 返回数据在矩阵块内的行号 |
| `wr_col_base` | 输入 | `[$clog2(SIZE)-1:0]` | — | 无符号 | DMA 返回数据首通道在矩阵块内的列号 |
| `wr_data` | 输入 | `[DATA_WIDTH-1:0]` | `[DMA_LANES]` | 有符号 | DMA 返回的待写入输入元素数组 |
| `wr_valid` | 输入 | `1` | `[DMA_LANES]` | 无符号 | DMA 返回各元素通道的写入有效标记 |
| `wr_use_16bits` | 输入 | `1` | — | 无符号 | DMA 返回元素的 16 位格式标志；当前缓存管理器内部未使用 |
| `l1_start` | 输入 | `1` | — | 无符号 | ctrl 一次性指定 L1 组的起始/终止 slot，cache_mgr 自主完成整组输出；L1 组发送启动脉冲 |
| `l1_slot_start` | 输入 | `[((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0]` | — | 无符号 | 当前 L1 组发送范围的起始缓存槽号 |
| `l1_slot_end` | 输入 | `[((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0]` | — | 无符号 | 当前 L1 组发送范围的末尾缓存槽号，包含末尾槽并支持回绕 |
| `l1_is_init` | 输入 | `1` | — | 无符号 | 当前 L1 组处于部分和初始化阶段的标志，随行数据传递 |
| `l1_calc_done` | 输入 | `1` | — | 无符号 | 当前 L1 组处于最终累加阶段的标志，随行数据传递 |
| `slot_rows` | 输入 | `[$clog2(SIZE + 1)-1:0]` | `[SLOT_BLOCKS]` | 无符号 | 各缓存槽中需要发送的有效行数 |
| `row_table_index` | 输出 | `[((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0]` | `[3]` | 无符号 | 当前读取与后续预读所需的三个缓存槽号 |
| `row_table_value` | 输入 | `[$clog2(SIZE+1)-1:0]` | `[3]` | 无符号 | 三个查询槽号返回的有效行数 |
| `tile_done` | 输出 | `1` | — | 无符号 | 单 tile 输出完成 |
| `l1_done` | 输出 | `1` | — | 无符号 | L1 组全部输出完成 |
| `ia_tile_start` | 输出 | `1` | — | 无符号 | 提前两个周期指示单 tile 首行 |
| `ia_out` | 输出 | `[DATA_WIDTH-1:0]` | `[SIZE]` | 有符号 | 发送到脉动阵列的完整输入行 |
| `ia_row_valid` | 输出 | `1` | — | 无符号 | 当前完整输入行有效 |
| `ia_is_init_data` | 输出 | `1` | — | 无符号 | 当前有效行属于部分和初始化阶段 |
| `ia_calc_done` | 输出 | `1` | — | 无符号 | 当前有效行完成最终累加 |

### `ia_loader_ctrl`

源文件：`rtl/npu/loaders/ia/ia_loader_ctrl.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `clk` | 输入 | `1` | — | 无符号 | 工作时钟 |
| `rst_n` | 输入 | `1` | — | 无符号 | 低有效复位 |
| `cfg_compact` | 输入 | `1` | — | 无符号 | 输入缓存采用 8 位紧凑存储 |
| `cfg_cache_blocks` | 输入 | `[31:0]` | — | 无符号 | 当前任务可使用的物理输入缓存块数 |
| `cfg_slot_mask` | 输入 | `[((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0]` | — | 无符号 | 预先计算的有效缓存槽号掩码 |
| `cfg_valid` | 输入 | `1` | — | 无符号 | 配置有效标志；当前控制器使用 `init_start` 启动，未使用此输入 |
| `cfg_k` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前流式矩阵的行数 |
| `cfg_n` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前流式矩阵的累加维度长度 |
| `cfg_use_16bits` | 输入 | `1` | — | 无符号 | 流式输入元素采用 16 位格式 |
| `cfg_tile_packed` | 输入 | `1` | — | 无符号 | 输入矩阵采用连续分块布局 |
| `cfg_packed_reduction` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 连续分块布局使用的完整累加维度长度 |
| `cfg_packed_k_tiles` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 连续分块布局在累加维度上的矩阵块数 |
| `cfg_bias_by_row_mode` | 输入 | `1` | — | 无符号 | 偏置按流式矩阵行号选择 |
| `cfg_bias_at_end` | 输入 | `1` | — | 无符号 | 最后一次累加阶段才加入偏置 |
| `cfg_lhs_base` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 流式输入矩阵的首字节地址 |
| `cfg_lhs_row_stride_b` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 流式输入相邻行的字节步长 |
| `cfg_lhs_zp` | 输入 | `[REG_WIDTH-1:0]` | — | 有符号 | 流式输入元素的有符号零点 |
| `cfg_ia_reuse_num` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前输入分组复用的矩阵块数；R |
| `cfg_w_reuse_num` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 当前驻留操作数分组复用的矩阵块数；W |
| `horizontal_tile_num` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 累加维度的矩阵块总数 |
| `vertical_tile_num` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 流式行方向的矩阵块总数 |
| `l2_group_num` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 流式行方向的输入分组总数 |
| `l1_per_l2` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 每个输入分组包含的累加维度矩阵块数 |
| `ia_reuse_num_act` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 经过有效容量限制后的输入复用块数 |
| `output_col_tile_num` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 输出列方向的矩阵块总数 |
| `w_groups_total` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 驻留操作数的分组总数 |
| `w_group_last_width` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 最后一个驻留操作数分组的有效块数 |
| `rsp_beats_per_row_normal` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 普通矩阵块每行返回的数据拍数 |
| `rsp_beats_per_row_last` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 累加维度末尾矩阵块每行返回的数据拍数 |
| `rsp_rows_last_tile` | 输入 | `[REG_WIDTH-1:0]` | — | 无符号 | 流式行末尾矩阵块的有效行数 |
| `cfg_frame_rows_last` | 输入 | `[31:0]` | — | 无符号 | 最后一个输入帧的有效行数 |
| `init_start` | 输入 | `1` | — | 无符号 | 从 IDLE→INIT 的触发 |
| `load_ia_req` | 输出 | `1` | — | 无符号 | 请求输入块 DMA 装载 |
| `load_ia_granted` | 输入 | `1` | — | 无符号 | 输入块 DMA 装载请求已获授予 |
| `send_ia_trigger` | 输入 | `1` | — | 无符号 | 启动已就绪输入分组的行输出 |
| `ia_data_valid` | 输出 | `1` | — | 无符号 | 当前输入分组已经就绪，可启动发送 |
| `ps_frame_rows` | 输出 | `[31:0]` | — | 无符号 | 当前部分和帧的有效行数 |
| `ps_frame_id` | 输出 | `[31:0]` | — | 无符号 | 当前部分和帧的槽号 |
| `ps_frame_init` | 输出 | `1` | — | 无符号 | 当前帧处于首次累加，初始化部分和 |
| `ps_frame_final` | 输出 | `1` | — | 无符号 | 当前帧处于最终累加，生成输出 |
| `ia_sending_done` | 输出 | `1` | — | 无符号 | 当前输入分组的全部行发送完成 |
| `ia_l1_switch` | 输出 | `1` | — | 无符号 | 当前输入复用分组边界切换 |
| `bias_sleep` | 输出 | `1` | — | 无符号 | 当前输入组无需读取初始化偏置 |
| `bias_load_sleep` | 输出 | `1` | — | 无符号 | 当前任务阶段暂停偏置装载 |
| `bias_switch` | 输出 | `1` | — | 无符号 | 切换当前偏置分组 |
| `bias_last_loop` | 输出 | `1` | — | 无符号 | 当前偏置分组进入最后一次复用 |
| `all_done` | 输出 | `1` | — | 无符号 | 全部完成，回 IDLE |
| `tl_start` | 输出 | `1` | — | 无符号 | 已获得 DMA 使用许可，启动矩阵块装载 |
| `tl_base_addr` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 待装载矩阵块的首字节地址 |
| `tl_p0` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 待装载矩阵块的起始逻辑行坐标 |
| `tl_q0` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 待装载矩阵块的累加维度起点 |
| `tl_group` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 待装载矩阵块所属的调度分组编号 |
| `tl_row_stride` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 矩阵块相邻输入行的字节步长 |
| `tl_rows_to_read` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 矩阵块需要读取的有效行数 |
| `tl_valid_cols` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 矩阵块每行的有效元素数 |
| `tl_burst_len_m1` | 输出 | `[7:0]` | — | 无符号 | 矩阵块每行的 DMA 传输拍数减一 |
| `tl_slot_id` | 输出 | `[((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0]` | — | 无符号 | 本次装载写入的输入缓存槽号 |
| `tl_use_16bits` | 输出 | `1` | — | 无符号 | 本次装载元素使用 16 位格式 |
| `tl_lhs_zp` | 输出 | `[REG_WIDTH-1:0]` | — | 有符号 | 本次装载元素使用的有符号零点 |
| `tl_busy` | 输入 | `1` | — | 无符号 | DMA 矩阵块装载正在进行 |
| `tl_tile_done` | 输入 | `1` | — | 无符号 | DMA 已完成整个矩阵块的装载 |
| `request_valid` | 输出 | `1` | — | 无符号 | 用于提前缓存查询的装载候选有效 |
| `request_base_addr` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 装载候选的首字节地址 |
| `request_p0` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 装载候选的起始逻辑行坐标 |
| `request_q0` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 装载候选的累加维度起点 |
| `request_q0_base` | 输入 | `[REG_WIDTH-$clog2(SIZE)-1:0]` | — | 无符号 | 参与候选累加位置比较的基准块索引 |
| `request_q0_target` | 输入 | `[REG_WIDTH-$clog2(SIZE)-1:0]` | — | 无符号 | 参与候选累加位置比较的目标块索引 |
| `request_q0_matches` | 输出 | `1` | — | 无符号 | 候选累加位置与目标块索引相同 |
| `request_rows_target` | 输入 | `[$clog2(SIZE+1)-1:0]` | — | 无符号 | 缓存候选记录的有效行数 |
| `request_rows_matches` | 输出 | `1` | — | 无符号 | 本次装载行数与缓存候选记录相同 |
| `request_group` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 装载候选所属的调度分组编号 |
| `request_rows` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 装载候选需要读取的有效行数 |
| `request_cols` | 输出 | `[REG_WIDTH-1:0]` | — | 无符号 | 装载候选每行的有效元素数 |
| `request_burst_len_m1` | 输出 | `[7:0]` | — | 无符号 | 装载候选每行的 DMA 传输拍数减一 |
| `request_slot` | 输出 | `[((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0]` | — | 无符号 | 装载候选计划使用的缓存槽号 |
| `cache_l1_start` | 输出 | `1` | — | 无符号 | L1 组发送启动脉冲 |
| `cache_l1_slot_start` | 输出 | `[((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0]` | — | 无符号 | 当前 L1 组发送范围的起始缓存槽号 |
| `cache_l1_slot_end` | 输出 | `[((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0]` | — | 无符号 | 当前 L1 组发送范围的末尾缓存槽号，包含末尾槽并支持回绕 |
| `cache_l1_is_init` | 输出 | `1` | — | 无符号 | 当前 L1 组属于首个累加分块，需要初始化部分和 |
| `cache_l1_calc_done` | 输出 | `1` | — | 无符号 | 当前 L1 组属于最后一个累加分块 |
| `cache_slot_rows` | 输出 | `[$clog2(SIZE + 1)-1:0]` | `[SLOT_BLOCKS]` | 无符号 | 各缓存槽的有效行数；索引查询模式下该数组固定为零 |
| `cache_row_index` | 输入 | `[((SLOT_BLOCKS <= 1) ? 1 : $clog2(SLOT_BLOCKS))-1:0]` | `[3]` | 无符号 | 索引接口保留三个独立读地址，表数据由同一写端口更新；三个独立查询端口的输入缓存槽号 |
| `cache_row_value` | 输出 | `[$clog2(SIZE+1)-1:0]` | `[3]` | 无符号 | 三个查询槽号对应的有效行数 |
| `cache_tile_done` | 输入 | `1` | — | 无符号 | 单 tile 输出完成 |
| `cache_l1_done` | 输入 | `1` | — | 无符号 | L1 组全部输出完成 |

### `ia_row_step_register`

源文件：`rtl/npu/loaders/ia/ia_row_step_register.sv`。

| 端口 | 方向 | 打包位宽或范围 | 数组维度 | 符号 | 含义 |
|---|---|---|---|---|---|
| `clk` | 输入 | `1` | — | 无符号 | 工作时钟 |
| `rst_n` | 输入 | `1` | — | 无符号 | 低有效复位 |
| `i_enable` | 输入 | `1` | — | 无符号 | 接收本次配置并保存两类字节步长 |
| `i_tile_packed` | 输入 | `1` | — | 无符号 | 输入矩阵采用连续分块布局 |
| `i_use_16bits` | 输入 | `1` | — | 无符号 | 每个输入元素占两个字节 |
| `i_reuse_num` | 输入 | `[p_width-1:0]` | — | 无符号 | 一组输入复用的矩阵块数 |
| `i_row_stride` | 输入 | `[p_width-1:0]` | — | 无符号 | 普通行布局相邻行的字节步长 |
| `i_packed_tiles` | 输入 | `[p_width-1:0]` | — | 无符号 | 连续分块布局在累加维度上的矩阵块数 |
| `o_tile_step` | 输出 | `[p_width-1:0]` | — | 无符号 | 已保存的单个行矩阵块地址步长 |
| `o_group_step` | 输出 | `[p_width-1:0]` | — | 无符号 | 已保存的整个复用组地址步长 |
