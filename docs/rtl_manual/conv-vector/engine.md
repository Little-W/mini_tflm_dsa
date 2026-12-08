# 向量引擎

### `vector_engine`

![PE 累加输入选择](../figures/conv-vector/pe-acc-select.png)

图源：[pe-acc-select.drawio](../figures/conv-vector/pe-acc-select.drawio)；[SVG](../figures/conv-vector/pe-acc-select.svg)。`enabled` 表示 `compute_index + lane < active`；深度卷积同组旁路条件为 `depthwise && dw_commit_vld && dw_commit_index == compute_index`。结果连接 `g_pe[lane].u_pe` 的 `i_acc`，PE 接收时还按操作码处理累加初值。`pe_a` 在通道有效时取 `input_lane`，否则取零；`pe_b` 在深度卷积时取符号扩展的 `weight_lane`，其他模式取 `rhs_lane`。

引擎直接实例包括 `u_control`（`vector_engine_control`）、`u_address`（`vector_engine_address`）、`u_config_check`（`vector_config_check`）、`u_operand_store`（`vector_engine_operand_store`）、按 `PE_COUNT` 生成的 `g_pe[*].u_pe`（`vector_pe`）、`u_reduce_alu`（`vector_reduce_alu`）、`u_softmax`（`vector_softmax`）、`u_scalar_multiplier`（`vector_scalar_multiplier`）、`u_rounding`（`vector_round_shift`）、`u_activation`（`vector_activation_stage`）和 `u_writeback`（`vector_banked_writeback`）。

![深度卷积发射条件](../figures/conv-vector/dw-issue-flow.png)

图源：[dw-issue-flow.drawio](../figures/conv-vector/dw-issue-flow.drawio)；[SVG](../figures/conv-vector/dw-issue-flow.svg)。图表示 `DW_EXECUTE` 时的发射资格；窗口错误属于全局错误条件。最后一个通道组发射时，`dw_tap_advance` 与输入槽释放在同一周期产生。

![深度卷积核位置推进](../figures/conv-vector/dw-tap-flow.png)

图源：[dw-tap-flow.drawio](../figures/conv-vector/dw-tap-flow.drawio)；[SVG](../figures/conv-vector/dw-tap-flow.svg)。`dw_tap_advance` 有效时，末核位置进入 `DW_FINISH`，其余位置更新核索引和坐标后继续执行。

向量引擎连接任务控制、地址计算、操作数存储、计算单元和结果写回，支持向量求和与极值计算、逐元素乘法、量化加法、深度卷积、池化及 Softmax。`TILE` 为分块通道数，`BUS_WIDTH` 为 DMA 数据宽度，`DMA_SIZE` 为输入存储索引空间，`PE_COUNT` 为并行计算单元数，`WINDOW_LANES` 为窗口返回通道数。`SHARED_QUANT_ENABLE` 和 `SHARED_STORAGE_ENABLE` 分别选择共享量化器和共享存储，`QUANT_LANES`、`SHARED_STORAGE_ADDR_WIDTH` 指定相应尺寸，`MAX_TAPS` 和 `POOL_MAX_TAPS` 限制窗口位置数。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 向量引擎工作时钟。 |
| `rst_n` | 输入 | 1 | 低有效异步复位。 |
| `start` | 输入 | 1 | 提交新的向量任务。 |
| `cfg` | 输入 | `$bits(vector_engine_cfg_t)` | 提供向量任务配置。 |
| `ready` | 输出 | 1 | 指示可接收新任务。 |
| `done_valid` | 输出 | 1 | 指示任务完成信息有效。 |
| `done_ready` | 输入 | 1 | 表示调用方接收完成信息。 |
| `error` | 输出 | 2 | 报告任务错误分类。 |
| `dma_cfg_valid` | 输出 | 1 | 指示 DMA 配置请求有效。 |
| `dma_cfg_ready` | 输入 | 1 | 指示 DMA 可接收配置。 |
| `dma_conv_enable` | 输出 | 1 | 启用卷积窗口读取。 |
| `dma_range_enable` | 输出 | 1 | 启用地址范围检查。 |
| `dma_conv_cfg` | 输出 | `$bits(conv_cfg_t)` | 提供卷积窗口几何和地址配置。 |
| `dma_range_base` | 输出 | 32 位 × 4 | 提供四个读取区间的起始地址。 |
| `dma_range_end` | 输出 | 33 位 × 4 | 提供四个读取区间不包含的右端点。 |
| `win_req_valid` | 输出 | 1 | 指示窗口读取请求有效。 |
| `win_req_ready` | 输入 | 1 | 指示窗口前端可接收请求。 |
| `win_req_p0` | 输出 | 32 | 指示窗口请求的输出空间起点。 |
| `win_req_q0` | 输出 | 32 | 指示窗口请求的累加位置起点。 |
| `win_req_cols` | 输出 | 32 | 指示请求的有效通道数。 |
| `win_req_tag` | 输出 | 2 | 指示请求分配的输入槽位。 |
| `win_rsp_valid` | 输入 | 1 | 指示窗口响应有效。 |
| `win_rsp_ready` | 输出 | 1 | 指示引擎可接收窗口响应。 |
| `win_rsp_tag` | 输入 | 2 | 指示响应所属输入槽位。 |
| `win_rsp_col` | 输入 | 32 | 指示响应的起始列。 |
| `win_rsp_data` | 输入 | 有符号 16 位 × `WINDOW_LANES` | 提供并行窗口元素。 |
| `win_rsp_mask` | 输入 | `WINDOW_LANES` | 标记各窗口元素有效。 |
| `win_rsp_last` | 输入 | 1 | 标记当前窗口请求的末次响应。 |
| `win_rsp_error` | 输入 | 1 | 报告窗口读取错误。 |
| `win_busy` | 输入 | 1 | 指示窗口前端存在未完成请求。 |
| `quant_req_valid` | 输出 | 1 | 指示共享量化请求有效。 |
| `quant_req_ready` | 输入 | 1 | 指示共享量化流水可接收请求。 |
| `quant_req_tag` | 输出 | 1 | 指示量化结果存储槽。 |
| `quant_req_accumulator` | 输出 | 有符号 32 位 × `TILE` | 提供各通道待量化累加结果。 |
| `quant_req_multiplier` | 输出 | 有符号 32 位 × `TILE` | 提供各通道量化乘数。 |
| `quant_req_right` | 输出 | 6 位 × `TILE` | 提供各通道右移位数。 |
| `quant_req_mask` | 输出 | `TILE` | 标记请求中有效的通道。 |
| `quant_req_offset` | 输出 | 有符号 32 位 | 提供输出零点偏移。 |
| `quant_req_minimum` | 输出 | 有符号 32 位 | 提供激活下限。 |
| `quant_req_maximum` | 输出 | 有符号 32 位 | 提供激活上限。 |
| `quant_rsp_valid` | 输入 | 1 | 指示共享量化结果有效。 |
| `quant_rsp_tag` | 输入 | 1 | 指示结果所属存储槽。 |
| `quant_rsp_data` | 输入 | 有符号 8 位 × `TILE` | 返回各通道量化字节。 |
| `o_weight_read_en` | 输出 | 1 | 使能共享权重读取。 |
| `o_weight_read_addr` | 输出 | `SHARED_STORAGE_ADDR_WIDTH` | 指定权重读取地址，单位为 16 字节。 |
| `i_weight_read_valid` | 输入 | 1 | 指示共享权重返回有效。 |
| `i_weight_read_data` | 输入 | 128 | 返回共享权重数据。 |
| `o_weight_write_en` | 输出 | 1 | 使能共享权重写入。 |
| `o_weight_write_addr` | 输出 | `SHARED_STORAGE_ADDR_WIDTH` | 指定权重写入地址，单位为 16 字节。 |
| `o_weight_write_data` | 输出 | 128 | 提供共享权重写入数据。 |
| `o_weight_write_mask` | 输出 | 16 | 指定共享权重各字节写入使能。 |
| `o_ps_read_en` | 输出 | 1 | 使能共享部分和读取。 |
| `o_ps_read_addr` | 输出 | `SHARED_STORAGE_ADDR_WIDTH` | 指定部分和读取地址，单位为 64 字节。 |
| `i_ps_read_valid` | 输入 | 1 | 指示部分和读取返回有效。 |
| `i_ps_read_data` | 输入 | 512 | 返回共享部分和数据。 |
| `o_ps_write_en` | 输出 | 1 | 使能共享部分和写入。 |
| `o_ps_write_addr` | 输出 | `SHARED_STORAGE_ADDR_WIDTH` | 指定部分和写入地址，单位为 64 字节。 |
| `o_ps_write_data` | 输出 | 512 | 提供共享部分和写入数据。 |
| `i_storage_error` | 输入 | 1 | 报告共享存储访问错误。 |
| `rd_req` | 输出 | 1 | 申请 DMA 读取资源。 |
| `rd_start` | 输出 | 1 | 启动已授权的 DMA 读取。 |
| `rd_granted` | 输入 | 1 | 指示 DMA 读取资源已授权。 |
| `rd_im2col` | 输出 | 1 | 选择卷积窗口读取模式。 |
| `rd_p0` | 输出 | 32 | 指定卷积读取的输出空间起点。 |
| `rd_q0` | 输出 | 32 | 指定卷积读取的累加位置起点。 |
| `rd_base_addr` | 输出 | 32 | 指定线性读取的字节起始地址。 |
| `rd_row_stride` | 输出 | 32 | 指定相邻读取行的字节步长。 |
| `rd_rows_to_read` | 输出 | 32 | 指定读取行数。 |
| `rd_valid_cols` | 输出 | 32 | 指定每行保留的有效列数。 |
| `rd_burst_len_m1` | 输出 | 8 | 指定读取突发长度减一。 |
| `rd_use_16bits` | 输出 | 1 | 指示输入元素采用 16 位格式。 |
| `rd_busy` | 输入 | 1 | 指示 DMA 读取正在进行。 |
| `rd_done` | 输入 | 1 | 指示读取事务完成。 |
| `rd_error` | 输入 | 1 | 报告读取事务错误。 |
| `rd_data` | 输入 | 有符号 16 位 × `BUS_WIDTH/8` | 提供 DMA 返回的格式化元素。 |
| `rd_valid` | 输入 | 1 位 × `BUS_WIDTH/8` | 标记 DMA 返回元素有效。 |
| `rd_col_base` | 输入 | `$clog2(DMA_SIZE)` | 指示返回数据起始列位置。 |
| `rd_raw_data` | 输入 | `BUS_WIDTH` | 提供 DMA 返回的原始总线数据。 |
| `rd_raw_valid` | 输入 | 1 | 指示 DMA 原始总线数据有效。 |
| `wr_req` | 输出 | 1 | 申请 DMA 写入资源。 |
| `wr_start` | 输出 | 1 | 启动已授权的 DMA 写入。 |
| `wr_granted` | 输入 | 1 | 指示 DMA 写入资源已授权。 |
| `wr_base_addr` | 输出 | 32 | 指定结果写入字节起始地址。 |
| `wr_row_stride` | 输出 | 32 | 指定相邻结果行的字节步长。 |
| `wr_rows_to_write` | 输出 | 32 | 指定结果写入行数。 |
| `wr_burst_len_m1` | 输出 | 8 | 指定写入突发长度减一。 |
| `src_wdata` | 输出 | `BUS_WIDTH` | 提供 DMA 结果总线数据。 |
| `src_wmask` | 输出 | `BUS_WIDTH/8` | 指示结果总线各字节有效。 |
| `src_wvalid` | 输出 | 1 | 指示结果数据有效。 |
| `src_wready` | 输入 | 1 | 指示 DMA 可接收结果数据。 |
| `wr_busy` | 输入 | 1 | 指示 DMA 写入正在进行。 |
| `wr_done` | 输入 | 1 | 指示写入事务完成。 |
| `wr_error` | 输入 | 1 | 报告写入事务错误。 |

控制器在空闲时接收 `start` 和 `cfg`，先检查配置并提交 DMA 配置，再按照运算模式读取操作数、执行计算和写回结果。窗口请求与响应分别在各自的 `valid && ready` 时传输；写数据在 `src_wvalid && src_wready` 时传输。深度卷积使用两个结果槽保存量化与待写回数据，允许计算、量化及写回重叠执行。其中，INT16 深度卷积路径通过 `s16_dw_vector_accum_grouped` 实现两组共 16 通道的分时 8 路乘积累加（支持同组同通道前递并在快照阶段叠加 64 位偏置），通过 `s16_output_dma_bridge` 完成写回打包与快速完成排空，并由 `s16_window_coverage` 在窗口响应阶段执行投机覆盖与错误检查。任务完成信息保持有效直至 `done_ready`；失败时控制器等待已经发出的工作排空，再报告完成。

![任务接收与完成握手示例](../figures/conv-vector/timing/task-handshake.png)

上图示例中 `rst_n=1`，以 `clk` 上升沿为采样边沿。`ready` 与 `start` 同时有效时接收任务；完成信息在 `done_valid && done_ready` 的上升沿被接收。断裂符号表示任务执行期间省略了可变数量的周期；图中完成响应等待一个周期仅为示例。图源及输出：[JSON5](../figures/conv-vector/timing/task-handshake.json5)、[SVG](../figures/conv-vector/timing/task-handshake.svg)、[HTML](../figures/conv-vector/timing/task-handshake.html)。
