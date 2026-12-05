# 矩阵执行

下文的 IA 表示输入激活数据，kernel、bias 和 quant 分别表示驻留操作数、偏置和量化参数的读取客户端。WS 表示权重驻留数据流，IS 表示输入驻留数据流，分别在计算阵列中保留权重和输入。

[返回 NPU 顶层索引](../top.md)

## 矩阵执行

![矩阵任务与帧命令处理](../figures/top/matrix-engine-flow.png)

[编辑矩阵任务图](../figures/top/matrix-engine-flow.drawio)

`use_frame_commands_s2=1` 选择帧模式。帧命令通过 `frame_command_valid && frame_command_ready` 接收；`frame_execute_start` 表示已接收地址结果。帧执行完成要求计算和部分和存储完成；最终帧还要求输出完成。`frame_scheduler_done` 给出帧调度器的任务完成状态。

帧模式下的任务提交、帧命令和完成条件见上图；直接执行模式由配置提交事件启动控制器。帧调度与命令处理见[帧调度器](../control/ps_window_scheduler.md)。

`npu_matrix_engine` 的接口包括任务配置和接收条件、IA/kernel/bias/quant DMA 请求与返回、输出 DMA 写数据、共享 IA/部分和存储端口、可选向量共享量化请求，以及控制器完成和容量故障。DMA 客户端先发出 `o_load_*_req` 并接收相应 `i_load_*_granted`，实际传输由各加载器的 `*_dma_start`、`*_dma_busy`、`*_dma_done` 和写入有效信号协调。输出数据通过 `o_oa_dma_src_wvalid` 与 `i_oa_dma_src_wready` 握手。

WS 模式中流式维度对应输出行，驻留维度对应输出列；IS 模式交换两者，操作数基址、步长和零点的选择也相应交换。帧调度启用时，`command_valid && command_ready` 接收一帧；地址准备结果有效且控制器就绪时启动执行。当前帧须满足计算、部分和存储以及末帧所需输出的完成条件。直接执行时使用输出完成信号。`p_shared_ram_enabled=0` 会使矩阵存储配置无效。

## 模块端口

类型、位宽、数组维度及默认输入值使用 RTL 原始表达式。

### `npu_matrix_engine`

来源：[`npu_matrix_engine.sv`](../../../rtl/npu/top/npu_matrix_engine.sv)。

| 方向 | 端口声明 | 含义 |
| --- | --- | --- |
| input | `wire logic i_abort_pending` | 当前任务正在等待终止和资源释放。 |
| input | `wire logic signed [p_reg_width-1:0] i_act_max` | 输出激活值的上限。 |
| input | `wire logic signed [p_reg_width-1:0] i_act_min` | 输出激活值的下限。 |
| input | `wire logic [p_reg_width-1:0] i_bias_base` | 偏置数组的字节基址。 |
| input | `wire logic i_bias_dma_busy` | 偏置 DMA：正在执行传输。 |
| input | `wire logic i_bias_dma_done` | 偏置 DMA：当前传输完成。 |
| input | `wire logic [$clog2(p_bias_dma_size)-1:0] i_bias_dma_wr_col_base` | 偏置 DMA：返回数据的首个写入列号。 |
| input | `wire logic signed [7:0] i_bias_dma_wr_data [p_bus_width/8]` | 偏置 DMA：返回的逐通道写入数据。 |
| input | `wire logic [$clog2(p_bias_dma_size)-1:0] i_bias_dma_wr_row` | 偏置 DMA：返回数据的写入行号。 |
| input | `wire logic i_bias_dma_wr_slot` | 偏置 DMA：返回数据的缓存槽号。 |
| input | `wire logic i_bias_dma_wr_use_16bits` | 偏置 DMA：返回数据采用十六位元素。 |
| input | `wire logic i_bias_dma_wr_valid [p_bus_width/8]` | 偏置 DMA：返回数据各通道的写入有效标志。 |
| input | `wire logic i_calc_start` | 开始接收新的计算任务。 |
| input | `wire logic i_cfg_16bits_ia` | 输入激活采用十六位元素。 |
| input | `wire logic i_cfg_16x8` | 选择十六位输入与八位权重的计算格式。 |
| input | `wire logic [p_reg_width-1:0] i_cfg_col_groups` | 驻留维度的分块组数，WS 对应输出列，IS 对应输出行。 |
| input | `wire logic [p_reg_width-1:0] i_cfg_col_tail_tiles` | 最后一个驻留维度分组的有效分块数。 |
| input | `wire conv_im2col_pkg::conv_cfg_t i_cfg_conv` | 卷积的图像、卷积核及步长配置。 |
| input | `wire logic i_cfg_conv_enable` | 启用卷积窗口展开。 |
| input | `wire logic i_cfg_dataflow_mode` | 请求的数据流模式，置位选择输入驻留。 |
| input | `wire logic i_cfg_dataflow_mode_eff` | 经过能力配置筛选的数据流模式。 |
| input | `wire logic [p_reg_width-1:0] i_cfg_ia_reuse_num` | 流式操作数分块的复用数量。 |
| input | `wire logic i_cfg_rhs_tile_packed` | 右操作数采用分块打包存储。 |
| input | `wire logic [p_reg_width-1:0] i_cfg_row_groups` | 流式维度的分块组数，WS 对应输出行，IS 对应输出列。 |
| input | `wire logic [p_reg_width-1:0] i_cfg_row_tail_tiles` | 最后一个流式维度分组的有效分块数。 |
| input | `wire logic [31:0] i_cfg_shared_ia_banks` | 为输入激活分配的共享存储分组数。 |
| input | `wire logic i_cfg_vector_enable` | 启用向量计算任务。 |
| input | `wire logic [p_reg_width-1:0] i_cfg_w_reuse_num` | 驻留操作数分块的复用数量。 |
| input | `wire logic clk` | 模块工作时钟。 |
| input | `wire conv_im2col_pkg::conv_cfg_t i_conv_cfg_q` | 已保存的卷积配置。 |
| input | `wire logic rst_n` | 低有效复位输入。 |
| input | `wire logic [p_reg_width-1:0] i_dst_base` | 输出矩阵的字节基址。 |
| input | `wire logic [p_reg_width-1:0] i_dst_row_stride_b` | 输出矩阵相邻行的字节间隔。 |
| input | `wire logic signed [p_reg_width-1:0] i_dst_zp` | 输出结果的量化零点。 |
| input | `wire logic signed [31:0] i_dw_quant_accumulator [p_size]` | 逐通道深度卷积累加结果。 |
| input | `wire logic [p_size-1:0] i_dw_quant_mask` | 本次深度卷积量化请求的有效通道掩码。 |
| input | `wire logic signed [31:0] i_dw_quant_maximum` | 深度卷积量化输出的激活上限。 |
| input | `wire logic signed [31:0] i_dw_quant_minimum` | 深度卷积量化输出的激活下限。 |
| input | `wire logic signed [31:0] i_dw_quant_multiplier [p_size]` | 各深度卷积通道使用的量化乘数。 |
| input | `wire logic signed [31:0] i_dw_quant_offset` | 深度卷积量化后的输出偏移。 |
| input | `wire logic i_dw_quant_req_tag` | 深度卷积量化请求的返回标签。 |
| input | `wire logic i_dw_quant_req_valid` | 深度卷积量化请求有效。 |
| input | `wire logic [5:0] i_dw_quant_right [p_size]` | 各深度卷积通道使用的右移位数。 |
| input | `wire logic i_ia_dma_busy` | 输入激活 DMA：正在执行传输。 |
| input | `wire logic i_ia_dma_done` | 输入激活 DMA：当前传输完成。 |
| input | `wire logic [$clog2(p_size)-1:0] i_ia_dma_wr_col_base` | 输入激活 DMA：返回数据的首个写入列号。 |
| input | `wire logic signed [p_ia_data_width-1:0] i_ia_dma_wr_data [p_matrix_input_lanes]` | 输入激活 DMA：返回的逐通道写入数据。 |
| input | `wire logic [$clog2(p_size)-1:0] i_ia_dma_wr_row` | 输入激活 DMA：返回数据的写入行号。 |
| input | `wire logic [p_ia_cache_slot_w-1:0] i_ia_dma_wr_slot` | 输入激活 DMA：返回数据的缓存槽号。 |
| input | `wire logic i_ia_dma_wr_use_16bits` | 输入激活 DMA：返回数据采用十六位元素。 |
| input | `wire logic i_ia_dma_wr_valid [p_matrix_input_lanes]` | 输入激活 DMA：返回数据各通道的写入有效标志。 |
| input | `wire logic [127:0] i_ia_ram_read_data [0:1]` | 输入激活共享存储：各端口返回的读取数据。 |
| input | `wire logic [p_reg_width-1:0] i_k` | 矩阵计算的输出行数。 |
| input | `wire logic i_kernel_dma_busy` | 卷积核 DMA：正在执行传输。 |
| input | `wire logic i_kernel_dma_done` | 卷积核 DMA：当前传输完成。 |
| input | `wire logic [$clog2(p_size)-1:0] i_kernel_dma_wr_col_base` | 卷积核 DMA：返回数据的首个写入列号。 |
| input | `wire logic signed [p_kernel_data_width-1:0] i_kernel_dma_wr_data [p_matrix_input_lanes]` | 卷积核 DMA：返回的逐通道写入数据。 |
| input | `wire logic [$clog2(p_size)-1:0] i_kernel_dma_wr_row` | 卷积核 DMA：返回数据的写入行号。 |
| input | `wire logic i_kernel_dma_wr_slot` | 卷积核 DMA：返回数据的缓存槽号。 |
| input | `wire logic i_kernel_dma_wr_valid [p_matrix_input_lanes]` | 卷积核 DMA：返回数据各通道的写入有效标志。 |
| input | `wire logic [p_reg_width-1:0] i_lhs_base` | 左操作数矩阵的字节基址。 |
| input | `wire logic [p_reg_width-1:0] i_lhs_row_stride_b` | 左操作数相邻行的字节间隔。 |
| input | `wire logic signed [p_reg_width-1:0] i_lhs_zp` | 左操作数的量化零点。 |
| input | `wire logic i_load_bias_granted` | 偏置读取已获得共享 DMA 资源授权。 |
| input | `wire logic i_load_ia_granted` | 输入激活读取已获得共享 DMA 资源授权。 |
| input | `wire logic i_load_quant_granted` | 量化参数读取已获得共享 DMA 资源授权。 |
| input | `wire logic i_load_weight_granted` | 卷积核读取已获得共享 DMA 资源授权。 |
| input | `wire logic [p_reg_width-1:0] i_m` | 矩阵计算的输出列数。 |
| input | `wire logic [p_reg_width-1:0] i_n` | 矩阵计算的累加维度长度。 |
| input | `wire logic i_oa_dma_busy` | 输出 DMA：正在执行传输。 |
| input | `wire logic i_oa_dma_done` | 输出 DMA：当前传输完成。 |
| input | `wire logic i_oa_dma_src_wready` | 输出 DMA：写入器能够接收新的数据。 |
| input | `wire logic i_operand_loader_flush_q` | 清除当前任务的操作数加载状态。 |
| input | `wire logic [31:0] i_ps_control_q` | 已保存的部分和容量及格式控制字段。 |
| input | `wire logic [127:0] i_ps_ram_read_data [0:3]` | 部分和共享存储：各端口返回的读取数据。 |
| input | `wire logic signed [p_reg_width-1:0] i_q_mult_pt` | 逐张量量化乘数或逐通道乘数数组地址。 |
| input | `wire logic signed [p_reg_width-1:0] i_q_shift_pt` | 逐张量量化移位量或逐通道移位数组地址。 |
| input | `wire logic [p_bus_width-1:0] i_quant_dma_raw_data` | 量化参数 DMA 返回的原始总线数据。 |
| input | `wire logic i_quant_dma_raw_valid` | 量化参数 DMA 原始返回数据有效。 |
| input | `wire logic [p_reg_width-1:0] i_rhs_base` | 右操作数矩阵的字节基址。 |
| input | `wire logic [p_reg_width-1:0] i_rhs_col_stride_b` | 右操作数相邻列的字节间隔。 |
| input | `wire logic signed [p_reg_width-1:0] i_rhs_zp` | 右操作数的量化零点。 |
| input | `wire logic i_run_conv` | 当前已接收任务采用卷积模式。 |
| input | `wire logic i_run_lhs_tile_packed` | 当前任务的左操作数采用分块打包存储。 |
| input | `wire logic i_run_rhs_tile_packed` | 当前任务的右操作数采用分块打包存储。 |
| input | `wire logic i_run_vector` | 当前已接收任务采用向量模式。 |
| input | `wire logic i_sa_ready` | 计算阵列及其控制逻辑允许接收任务。 |
| input | `wire logic i_task_completion_accept` | 本周期接收任务完成响应的事件。 |
| input | `wire logic i_use_per_channel` | 请求使用逐通道量化参数。 |
| input | `wire logic i_vector_start_fire` | 本周期开始向量任务的事件。 |
| input | `wire logic i_write_oa_granted` | 输出数据写入已获得共享 DMA 资源授权。 |
| output | `logic [p_reg_width-1:0] o_bias_dma_base_addr` | 偏置 DMA：传输起始字节地址。 |
| output | `logic [7:0] o_bias_dma_burst_len_m1` | 偏置 DMA：每行突发的传输拍数减一。 |
| output | `logic signed [p_reg_width-1:0] o_bias_dma_lhs_zp` | 偏置 DMA：读取数据使用的量化零点。 |
| output | `logic o_bias_dma_linear_read_mode` | 偏置 DMA：选择线性读取布局。 |
| output | `logic [p_reg_width-1:0] o_bias_dma_row_stride` | 偏置 DMA：相邻数据行的字节间隔。 |
| output | `logic [p_reg_width-1:0] o_bias_dma_rows_to_read` | 偏置 DMA：本次传输需要读取的行数。 |
| output | `logic o_bias_dma_slot_id` | 偏置 DMA：读取结果写入的缓存槽号。 |
| output | `logic o_bias_dma_start` | 偏置 DMA：启动已获授权的传输。 |
| output | `logic o_bias_dma_use_16bits` | 偏置 DMA：按十六位元素组织读取结果。 |
| output | `logic o_cfg_16x8_q [0:2]` | 各配置阶段采用十六位乘八位格式的标志。 |
| output | `logic [p_reg_width-1:0] o_cfg_ia_reuse_q [0:2]` | 各配置阶段保存的流式操作数分块复用数量。 |
| output | `logic o_cfg_stage2_fire` | 配置准备的第三阶段完成事件。 |
| output | `logic [p_reg_width-1:0] o_cfg_stream_k_q [0:2]` | 各配置阶段的流式维度长度，WS 为输出行数，IS 为输出列数。 |
| output | `logic [p_reg_width-1:0] o_cfg_stream_m_q [0:2]` | 各配置阶段的驻留维度长度，WS 为输出列数，IS 为输出行数。 |
| output | `logic o_cfg_use16_q [0:2]` | 各配置阶段采用十六位输入的标志。 |
| output | `logic [2:0] o_cfg_valid_q` | 三个配置准备阶段的有效标志。 |
| output | `logic [p_reg_width-1:0] o_cfg_w_reuse_q [0:2]` | 各配置阶段保存的驻留分块复用数量。 |
| output | `logic o_controller_done_valid` | 矩阵调度控制器的完成响应有效。 |
| output | `logic [1:0] o_controller_err_code` | 矩阵调度控制器的完成错误码。 |
| output | `logic [31:0] o_conv_range_base [4]` | 权重、偏置、乘数和移位数组的四个读取起始地址。 |
| output | `logic [32:0] o_conv_range_end [4]` | 四个允许读取区间的右端地址，不包含该地址。 |
| output | `logic o_ctrl_sa_ready` | 矩阵调度控制器允许接收任务。 |
| output | `logic o_dw_quant_req_ready` | 共享量化器可以接收深度卷积请求。 |
| output | `logic o_dw_quant_rsp_tag` | 深度卷积量化响应对应的请求标签。 |
| output | `logic o_dw_quant_rsp_valid` | 深度卷积量化结果有效。 |
| output | `logic o_exec_dma_job_init` | 初始化本任务的 DMA 执行状态。 |
| output | `logic o_frame_mode_q` | 当前任务采用帧调度方式。 |
| output | `logic o_frame_scheduler_ready` | 帧调度器允许接收新任务。 |
| output | `logic [p_reg_width-1:0] o_ia_dma_base_addr` | 输入激活 DMA：传输起始字节地址。 |
| output | `logic [7:0] o_ia_dma_burst_len_m1` | 输入激活 DMA：每行突发的传输拍数减一。 |
| output | `logic [p_reg_width-1:0] o_ia_dma_group` | 输入激活 DMA：卷积请求所属的通道组号。 |
| output | `logic o_ia_dma_im2col` | 输入激活 DMA：启用卷积窗口展开读取。 |
| output | `logic signed [p_reg_width-1:0] o_ia_dma_lhs_zp` | 输入激活 DMA：读取数据使用的量化零点。 |
| output | `logic o_ia_dma_linear_read_mode` | 输入激活 DMA：选择线性读取布局。 |
| output | `logic [p_reg_width-1:0] o_ia_dma_p0` | 输入激活 DMA：卷积展开矩阵的输出位置起点。 |
| output | `logic [p_reg_width-1:0] o_ia_dma_q0` | 输入激活 DMA：卷积展开矩阵的累加维度起点。 |
| output | `logic [p_reg_width-1:0] o_ia_dma_row_stride` | 输入激活 DMA：相邻数据行的字节间隔。 |
| output | `logic [p_reg_width-1:0] o_ia_dma_rows_to_read` | 输入激活 DMA：本次传输需要读取的行数。 |
| output | `logic [p_ia_cache_slot_w-1:0] o_ia_dma_slot_id` | 输入激活 DMA：读取结果写入的缓存槽号。 |
| output | `logic o_ia_dma_start` | 输入激活 DMA：启动已获授权的传输。 |
| output | `logic o_ia_dma_use_16bits` | 输入激活 DMA：按十六位元素组织读取结果。 |
| output | `logic o_ia_prefetch_idle` | 输入激活预取逻辑已空闲。 |
| output | `logic [p_shared_ia_addr_width-1:0] o_ia_ram_read_addr [0:1]` | 输入激活共享存储：各端口读取地址。 |
| output | `logic [1:0] o_ia_ram_read_en` | 输入激活共享存储：各端口读取使能。 |
| output | `logic [127:0] o_ia_ram_shared_write_data` | 输入激活共享存储：各写入端口共用的数据。 |
| output | `logic [p_shared_ia_addr_width-1:0] o_ia_ram_write_addr [0:1]` | 输入激活共享存储：各端口写入地址。 |
| output | `logic [127:0] o_ia_ram_write_data [0:1]` | 输入激活共享存储：各端口写入数据。 |
| output | `logic [1:0] o_ia_ram_write_en` | 输入激活共享存储：各端口写入使能。 |
| output | `logic [15:0] o_ia_ram_write_mask [0:1]` | 输入激活共享存储：各端口的字节写入掩码。 |
| output | `logic [p_reg_width-1:0] o_ia_reuse_num_eff` | 当前容量允许的流式操作数分块复用数量。 |
| output | `logic o_inner_done_valid` | 内部执行控制器的完成响应有效。 |
| output | `logic [1:0] o_inner_err_code` | 内部执行控制器的完成错误码。 |
| output | `logic o_is_mode` | 当前矩阵任务采用输入驻留模式。 |
| output | `logic [p_reg_width-1:0] o_kernel_dma_base_addr` | 卷积核 DMA：传输起始字节地址。 |
| output | `logic [7:0] o_kernel_dma_burst_len_m1` | 卷积核 DMA：每行突发的传输拍数减一。 |
| output | `logic [p_reg_width-1:0] o_kernel_dma_group` | 卷积核 DMA：卷积请求所属的通道组号。 |
| output | `logic o_kernel_dma_im2col` | 卷积核 DMA：启用卷积窗口展开读取。 |
| output | `logic signed [p_reg_width-1:0] o_kernel_dma_lhs_zp` | 卷积核 DMA：读取数据使用的量化零点。 |
| output | `logic o_kernel_dma_linear_read_mode` | 卷积核 DMA：选择线性读取布局。 |
| output | `logic [p_reg_width-1:0] o_kernel_dma_p0` | 卷积核 DMA：卷积展开矩阵的输出位置起点。 |
| output | `logic [p_reg_width-1:0] o_kernel_dma_q0` | 卷积核 DMA：卷积展开矩阵的累加维度起点。 |
| output | `logic [p_reg_width-1:0] o_kernel_dma_row_stride` | 卷积核 DMA：相邻数据行的字节间隔。 |
| output | `logic [p_reg_width-1:0] o_kernel_dma_rows_to_read` | 卷积核 DMA：本次传输需要读取的行数。 |
| output | `logic o_kernel_dma_slot_id` | 卷积核 DMA：读取结果写入的缓存槽号。 |
| output | `logic o_kernel_dma_start` | 卷积核 DMA：启动已获授权的传输。 |
| output | `logic o_kernel_dma_use_16bits` | 卷积核 DMA：按十六位元素组织读取结果。 |
| output | `logic o_kernel_prefetch_idle` | 卷积核预取逻辑已空闲。 |
| output | `logic o_load_bias_req` | 偏置读取的 DMA 资源请求。 |
| output | `logic o_load_ia_req` | 输入激活读取的 DMA 资源请求。 |
| output | `logic o_load_quant_req` | 量化参数读取的 DMA 资源请求。 |
| output | `logic o_load_weight_req` | 卷积核读取的 DMA 资源请求。 |
| output | `logic [p_reg_width-1:0] o_oa_dma_base_addr` | 输出 DMA：传输起始字节地址。 |
| output | `logic [7:0] o_oa_dma_burst_len_m1` | 输出 DMA：每行突发的传输拍数减一。 |
| output | `logic [p_reg_width-1:0] o_oa_dma_row_stride` | 输出 DMA：相邻数据行的字节间隔。 |
| output | `logic [p_reg_width-1:0] o_oa_dma_rows_to_read` | 输出 DMA：本次传输需要写入的行数。 |
| output | `logic [p_bus_width-1:0] o_oa_dma_src_wdata` | 输出 DMA：送入写入器的数据。 |
| output | `logic [p_bus_width/8-1:0] o_oa_dma_src_wmask` | 输出 DMA：送入写入器的有效字节掩码。 |
| output | `logic o_oa_dma_src_wvalid` | 输出 DMA：送入写入器的数据有效。 |
| output | `logic o_oa_dma_start` | 输出 DMA：启动已获授权的传输。 |
| output | `logic o_ps_capacity_fault` | 部分和存储容量不足或访问越界。 |
| output | `logic [p_shared_ps_addr_width-1:0] o_ps_ram_read_addr [0:3]` | 部分和共享存储：各端口读取地址。 |
| output | `logic [3:0] o_ps_ram_read_en` | 部分和共享存储：各端口读取使能。 |
| output | `logic [p_shared_ps_addr_width-1:0] o_ps_ram_write_addr [0:3]` | 部分和共享存储：各端口写入地址。 |
| output | `logic [127:0] o_ps_ram_write_data [0:3]` | 部分和共享存储：各端口写入数据。 |
| output | `logic [3:0] o_ps_ram_write_en` | 部分和共享存储：各端口写入使能。 |
| output | `logic [p_reg_width-1:0] o_quant_dma_base_addr` | 量化参数 DMA：传输起始字节地址。 |
| output | `logic [7:0] o_quant_dma_burst_len_m1` | 量化参数 DMA：每行突发的传输拍数减一。 |
| output | `logic signed [p_reg_width-1:0] o_quant_dma_lhs_zp` | 量化参数 DMA：读取数据使用的量化零点。 |
| output | `logic o_quant_dma_linear_read_mode` | 量化参数 DMA：选择线性读取布局。 |
| output | `logic [p_reg_width-1:0] o_quant_dma_row_stride` | 量化参数 DMA：相邻数据行的字节间隔。 |
| output | `logic [p_reg_width-1:0] o_quant_dma_rows_to_read` | 量化参数 DMA：本次传输需要读取的行数。 |
| output | `logic o_quant_dma_slot_id` | 量化参数 DMA：读取结果写入的缓存槽号。 |
| output | `logic o_quant_dma_start` | 量化参数 DMA：启动已获授权的传输。 |
| output | `logic o_quant_dma_use_16bits` | 量化参数 DMA：按十六位元素组织读取结果。 |
| output | `logic signed [7:0] o_requant_out [p_size]` | 矩阵结果重新量化后的逐通道数据。 |
| output | `logic o_run_compact` | 当前任务使用紧凑的八位输入存储。 |
| output | `logic o_shared_allocation_invalid` | 输入激活与部分和的共享容量分配无效。 |
| output | `logic [31:0] o_shared_ia_banks_q` | 当前任务分配给输入激活的共享存储分组数。 |
| output | `logic o_write_oa_req` | 输出数据写入的 DMA 资源请求。 |
