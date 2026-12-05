# 输出处理

下文的 WS 表示权重驻留数据流，IS 表示输入驻留数据流，S8 和 S16 分别表示 8 位和 16 位有符号结果。激活限幅表示将输出限制在配置的最小值和最大值之间：低于下限时输出下限，高于上限时输出上限。

[返回 NPU 顶层索引](../top.md)

## 输出处理

![输出处理接口](../figures/top/output-pipeline-ports.png)

[编辑输出处理图](../figures/top/output-pipeline-ports.drawio)

`npu_output_pipeline` 接收 `i_acc_data_valid` 和 `i_acc_data_out[p_size]`，通过 `registered_vector_add` 将结果与对应偏置相加并寄存，再由 `vec_requant` 执行量化和激活限幅。IS 模式按行使用偏置标量；WS 末帧需要偏置时使用保存的偏置向量。`i_exec_init_requant` 或 `i_ps_capacity_fault` 清除偏置加法有效状态。逐通道参数通过 `o_load_quant_req/i_load_quant_granted` 和量化 DMA 获取。

量化器提供 `o_requant_group_ready`，供分组启动前判断容量；可选的向量共享量化端口使用 `i_dw_quant_req_valid/o_dw_quant_req_ready` 接收请求，并以 `o_dw_quant_rsp_valid/o_dw_quant_rsp_tag` 返回结果。量化输出根据 `i_run_16x8` 进入 S8 或 S16 输出缓冲，`oa_writer` 使用 `o_write_oa_req/i_write_oa_granted` 获取 DMA 写资源，并通过有效、就绪、数据和字节掩码接口输出。`o_fifo_issue_blocked` 和 `o_fifo_issue_full_flag` 反映发送容量限制；`o_oa_calc_over` 表示当前输出写回完成。

## 模块端口

类型、位宽、数组维度及默认输入值使用 RTL 原始表达式。

### `npu_output_pipeline`

来源：[`npu_output_pipeline.sv`](../../../rtl/npu/top/npu_output_pipeline.sv)。

| 方向 | 端口声明 | 含义 |
| --- | --- | --- |
| input | `wire logic signed [31:0] i_acc_data_out [p_size]` | 计算阵列返回的有符号累加结果向量。 |
| input | `wire logic i_acc_data_valid` | 计算阵列累加结果有效。 |
| input | `wire logic signed [p_reg_width-1:0] i_act_max` | 量化输出的有符号激活上限。 |
| input | `wire logic signed [p_reg_width-1:0] i_act_min` | 量化输出的有符号激活下限。 |
| input | `wire logic [p_reg_width-1:0] i_bias_base` | 偏置存储首地址，零值表示未配置偏置。 |
| input | `wire logic signed [31:0] i_bias_group_scalar` | 当前输入驻留分组同步读出的标量偏置。 |
| input | `wire logic i_bias_sleep` | 抑制输入驻留模式的偏置分组启动。 |
| input | `wire logic i_bias_switch` | 推进输入驻留模式的偏置分组。 |
| input | `wire logic i_cfg_dataflow_mode_eff` | 量化使用的数据流方式，一表示输入驻留。 |
| input | `wire logic clk` | 输出处理流水线的工作时钟。 |
| input | `wire logic signed [31:0] i_compute_bias_latched [p_size]` | 计算阶段保存的逐通道偏置向量。 |
| input | `wire logic rst_n` | 低有效复位，清除输出处理的有效状态。 |
| input | `wire logic i_direct_output_cfg` | 允许最终结果直接进入输出写回。 |
| input | `wire logic [p_reg_width-1:0] i_dst_row_stride_b` | 外部输出矩阵相邻行的字节跨度。 |
| input | `wire logic signed [p_reg_width-1:0] i_dst_zp` | 量化结果需要加上的有符号输出零点。 |
| input | `wire logic signed [31:0] i_dw_quant_accumulator [p_size]` | 深度卷积提交的有符号累加结果向量。 |
| input | `wire logic [p_size-1:0] i_dw_quant_mask` | 深度卷积量化请求的有效通道掩码。 |
| input | `wire logic signed [31:0] i_dw_quant_maximum` | 深度卷积量化结果的有符号上限。 |
| input | `wire logic signed [31:0] i_dw_quant_minimum` | 深度卷积量化结果的有符号下限。 |
| input | `wire logic signed [31:0] i_dw_quant_multiplier [p_size]` | 深度卷积各通道的有符号量化乘数。 |
| input | `wire logic signed [31:0] i_dw_quant_offset` | 深度卷积量化结果需要加上的输出零点。 |
| input | `wire logic i_dw_quant_req_tag` | 随深度卷积量化结果返回的请求标签。 |
| input | `wire logic i_dw_quant_req_valid` | 深度卷积量化请求有效。 |
| input | `wire logic [5:0] i_dw_quant_right [p_size]` | 深度卷积各通道乘积的右移位数。 |
| input | `wire logic [31:0] i_exec_dst_base` | 当前执行任务的输出起始字节地址。 |
| input | `wire logic i_exec_init_oa` | 初始化当前执行任务的输出写回控制。 |
| input | `wire logic i_exec_init_requant` | 初始化量化配置并清除偏置加法有效状态。 |
| input | `wire logic [31:0] i_exec_k` | 输出写回的行维度长度。 |
| input | `wire logic [31:0] i_exec_m` | 输出写回的列维度长度及输入驻留偏置范围。 |
| input | `wire logic signed [31:0] i_exec_q_mult` | 整张量量化乘数或逐通道乘数表首地址。 |
| input | `wire logic signed [31:0] i_exec_q_shift` | 整张量量化移位量或逐通道移位表首地址。 |
| input | `wire logic [31:0] i_exec_stream_k` | 量化输入流的行维度长度。 |
| input | `wire logic [31:0] i_exec_stream_m` | 量化输入流的列维度长度。 |
| input | `wire logic i_frame_mode_q` | 已保存的整帧输出处理模式。 |
| input | `wire logic [p_reg_width-1:0] i_ia_reuse_num_eff` | 当前输入复用组包含的输出行分块数。 |
| input | `wire logic i_init_cfg_ia` | 初始化输入驻留偏置读取与分组位置。 |
| input | `wire logic i_init_cfg_oa` | 保存输出缓冲的行合并配置。 |
| input | `wire logic [p_is_bias_valid_w-1:0] i_is_bias_group_rows_target` | 输入驻留模式每个偏置分组的目标行数。 |
| input | `wire logic i_is_mode` | 当前任务采用输入驻留数据流。 |
| input | `wire logic i_load_quant_granted` | 量化参数装载请求取得资源授予。 |
| input | `wire logic [4:0] i_oa_chunk_cols_pre` | 待保存的权重驻留输出合并列数。 |
| input | `wire logic i_oa_dma_busy` | 输出 DMA 仍在执行写入。 |
| input | `wire logic i_oa_dma_done` | 当前输出 DMA 写入完成。 |
| input | `wire logic i_oa_dma_src_wready` | 输出 DMA 可接收当前写入数据拍。 |
| input | `wire logic i_oa_is_coalesce_pre` | 输入驻留模式允许合并相邻输出行。 |
| input | `wire logic i_oa_ws_coalesce_pre` | 权重驻留模式允许合并相邻输出行。 |
| input | `wire logic [p_s8_reserve_width-1:0] i_output_reserve_banks` | 八位输出缓冲需要预留的存储体数。 |
| input | `wire logic [p_s16_reserve_width-1:0] i_output_s16_ready_threshold` | 十六位输出缓冲允许接收的占用阈值。 |
| input | `wire logic [p_s16_reserve_width-1:0] i_output_s16_reserve_banks` | 十六位输出缓冲需要预留的存储体数。 |
| input | `wire logic [p_s8_reserve_width-1:0] i_output_s8_ready_threshold` | 八位输出缓冲允许接收的占用阈值。 |
| input | `wire logic i_output_pending = 1'b1` | 当前输入分组需要生成最终输出。 |
| input | `wire logic i_ps_capacity_fault` | 部分和容量异常，清除待处理的偏置结果。 |
| input | `wire logic [p_bus_width-1:0] i_quant_dma_raw_data` | DMA 返回的原始量化参数数据拍。 |
| input | `wire logic i_quant_dma_raw_valid` | DMA 返回的量化参数数据拍有效。 |
| input | `wire logic [31:0] i_requant_group_rows` | 即将送入量化器的分组行数。 |
| input | `wire logic i_requant_group_start` | 请求量化器预留下一组输入的处理容量。 |
| input | `wire logic i_run_16x8` | 当前任务采用十六位输出数据格式。 |
| input | `wire logic i_run_vector` | 当前执行向量任务，可使用共享深度卷积量化。 |
| input | `wire logic i_send_ia_trigger` | 触发当前输入分组并更新对应偏置读取位置。 |
| input | `wire logic i_tile_calc_over` | 当前累加结果为分块最后一行。 |
| input | `wire logic i_use_per_channel_eff` | 当前任务启用逐通道量化参数。 |
| input | `wire logic i_write_oa_granted` | 输出写回请求取得 DMA 资源授予。 |
| input | `wire logic i_ws_final_bias` | 当前权重驻留输出需要加入已保存偏置。 |
| output | `logic o_direct_final_stream` | 当前最终结果采用直接写回方式。 |
| output | `logic o_dw_quant_req_ready` | 共享量化器可接收深度卷积请求。 |
| output | `logic o_dw_quant_rsp_tag` | 深度卷积量化返回对应的请求标签。 |
| output | `logic o_dw_quant_rsp_valid` | 深度卷积量化结果有效。 |
| output | `logic o_fifo_full_flag` | 当前输出缓冲已达到需要暂停接收的容量阈值。 |
| output | `logic o_fifo_issue_full_flag` | 当前分组需要输出且缓冲容量不足。 |
| output | `logic [1:0] o_fifo_issue_blocked` | 八位和十六位输出格式各自的发送阻塞条件。 |
| output | `logic [p_is_bias_row_w-1:0] o_is_bias_read_idx` | 输入驻留分组下一次读取的标量偏置索引。 |
| output | `logic o_load_quant_req` | 请求装载逐通道量化参数。 |
| output | `logic o_oa_calc_over` | 当前任务的全部输出写回完成。 |
| output | `logic [p_reg_width-1:0] o_oa_dma_base_addr` | 当前输出 DMA 写入的起始字节地址。 |
| output | `logic [7:0] o_oa_dma_burst_len_m1` | 当前输出 DMA 每行的传输拍数减一。 |
| output | `logic [p_reg_width-1:0] o_oa_dma_row_stride` | 当前输出 DMA 相邻行起点的字节跨度。 |
| output | `logic [p_reg_width-1:0] o_oa_dma_rows_to_read` | 当前输出 DMA 需要写入的行数。 |
| output | `logic [p_bus_width-1:0] o_oa_dma_src_wdata` | 送往输出 DMA 的写入数据拍。 |
| output | `logic [p_bus_width/8-1:0] o_oa_dma_src_wmask` | 输出 DMA 数据拍的字节有效掩码。 |
| output | `logic o_oa_dma_src_wvalid` | 输出 DMA 写入数据拍有效。 |
| output | `logic o_oa_dma_start` | 启动当前输出 DMA 写入请求。 |
| output | `logic [p_reg_width-1:0] o_quant_dma_base_addr` | 当前量化参数 DMA 读取的起始字节地址。 |
| output | `logic [7:0] o_quant_dma_burst_len_m1` | 当前量化参数 DMA 的传输拍数减一。 |
| output | `logic signed [p_reg_width-1:0] o_quant_dma_lhs_zp` | 量化参数 DMA 的零点输入，固定为零。 |
| output | `logic o_quant_dma_linear_read_mode` | 量化参数 DMA 的线性读取方式标志。 |
| output | `logic [p_reg_width-1:0] o_quant_dma_row_stride` | 量化参数 DMA 相邻行起点的字节跨度。 |
| output | `logic [p_reg_width-1:0] o_quant_dma_rows_to_read` | 当前量化参数 DMA 需要读取的行数。 |
| output | `logic o_quant_dma_slot_id` | 量化参数 DMA 返回的目标槽号。 |
| output | `logic o_quant_dma_start` | 启动量化参数 DMA 读取请求。 |
| output | `logic o_quant_dma_use_16bits` | 量化参数 DMA 的十六位元素方式标志。 |
| output | `logic o_quant_params_valid` | 当前计算需要的量化参数已经准备完成。 |
| output | `logic o_requant_group_ready` | 量化器可接受下一组输入。 |
| output | `logic signed [7:0] o_requant_out [p_size]` | 完成量化和激活限幅的八位结果向量。 |
| output | `logic o_write_oa_req` | 请求取得输出 DMA 写回资源。 |
