# 向量任务控制

下文的激活限幅表示：小于配置下限时取下限，大于配置上限时取上限，其余值保持不变。源码位于 [`rtl/npu/vector/vector_control.sv`](../../../rtl/npu/vector/vector_control.sv)，包含主控制器 `vector_engine_control`、任务配置检查器 `vector_config_check` 以及错误与核位选择子模块 `vector_engine_error_select`、`vector_tap_update_select`。

## `vector_engine_control` 主控制器

![核位置与纵坐标选择的实例连接](../figures/conv-vector/tap-select-ports.png)

图源：[tap-select-ports.drawio](../figures/conv-vector/tap-select-ports.drawio)；[SVG](../figures/conv-vector/tap-select-ports.svg)。两条选择信号分别为 `tap_weight_select` 和 `tap_y_select`，其对应候选数据与选择结果分别连接两个 `onehot_mux`。其他直接实例包括 `vector_engine_error_select` 类型的 `u_error_select` 和 `unsigned_compare` 类型的 `u_next_position_compare`。

![任务接收与配置检查](../figures/conv-vector/control-check-flow.png)

图源：[control-check-flow.drawio](../figures/conv-vector/control-check-flow.drawio)；[SVG](../figures/conv-vector/control-check-flow.svg)。任务在 `IDLE` 接收；检查器就绪后进入 `CHECK_WAIT`，检查完成且无错误时保存检查结果并进入 `CONFIGURE`。

![DMA 配置与执行类型选择](../figures/conv-vector/control-configure-flow.png)

图源：[control-configure-flow.drawio](../figures/conv-vector/control-configure-flow.drawio)；[SVG](../figures/conv-vector/control-configure-flow.svg)。`CONFIGURE` 中 `dma_cfg_valid` 有效，等待 `dma_cfg_ready`，随后根据 `spatial` 选择空间任务或向量任务的初始化状态。

![DMA 操作数读取与检查](../figures/conv-vector/control-load-flow.png)

图源：[control-load-flow.drawio](../figures/conv-vector/control-load-flow.drawio)；[SVG](../figures/conv-vector/control-load-flow.svg)。`LOAD_REQ` 保持读取请求直到 `rd_granted`；读取完成时保存 `read_error_q`，在 `LOAD_VERIFY` 使用 `load_completion_error || param_bad_seen` 检查错误。无错误时按下表选择后续状态：

| `load_kind` | 后续选择 |
|---|---|
| `LD_WEIGHT` | `c.bias_base == 0` 时选择 `LD_MULT`，否则选择 `LD_BIAS`，返回 `LOAD_REQ`。 |
| `LD_BIAS` | 选择 `LD_MULT`，返回 `LOAD_REQ`。 |
| `LD_MULT` | 选择 `LD_SHIFT`，返回 `LOAD_REQ`。 |
| `LD_SHIFT` | 转入 `OUTPUT_INIT`。 |
| `LD_A` | `binary_vector` 时选择 `LD_B` 并返回 `LOAD_REQ`；否则 `softmax_s8` 时转入 `SOFT_START`，其余转入 `EXECUTE`。 |
| `LD_B` | `add_s8` 或 `zo_upd` 时转入 `ADD_MULT`，其余转入 `EXECUTE`。 |
| 其他 | 转入 `FAILED`。 |

![正常结束与完成响应](../figures/conv-vector/control-drain-flow.png)

图源：[control-drain-flow.drawio](../figures/conv-vector/control-drain-flow.drawio)；[SVG](../figures/conv-vector/control-drain-flow.svg)。`DRAIN` 的排空条件是 `!writeback_busy && !win_busy && input_reserved == 0 && !dw_work_pending && dma_cfg_ready`；条件同时满足后进入 `DONE`，完成响应保持至 `done_ready` 有效。

![错误状态的排空处理](../figures/conv-vector/control-failed-flow.png)

图源：[control-failed-flow.drawio](../figures/conv-vector/control-failed-flow.drawio)；[SVG](../figures/conv-vector/control-failed-flow.svg)。`FAILED` 等待 `i_input_drain_ready && !i_s16_pool_backend_busy` 后进入 `DONE`。写回、窗口响应、共享存储错误或 S16 池化故障均通过全局 `error_override` 使控制器转入 `FAILED`。

### Phase 1-B 流水化控制与面积时序瘦身（提交 `dffeb204` 与 `1bcdedd8`）

![VCE Phase 1-B 流水化增强与面积时序瘦身结构](../../figures/vce_phase1b_pool_dw_pipeline.png)

![VCE Phase 1-B DW_FINISH 零气泡折叠与 S16 AvgPool 快速通路时序](../../figures/timing_vce_dw_fold_pool.png)

当前 `vector_control.sv` 已包含以下 Phase 1-B 流水增强与面积时序重构（Artix-7 综合实测：LUT 由 `1,459` 降至 `1,111`，FDCE 由 `1,722` 降至 `66`，最大组合级数 `max_lvl` 由 `13` 降至 `12`）：

1. **`DW_FINISH` 零气泡折叠（`o_dw_fold_fire`）**：在 `DW_EXECUTE` 状态中，当 `!c.vector_s16 && (depthwise || pool_tap_fast_ok) && dw_tap_advance && tap_last_modulo && position_has_more && !tap_last_zero` 成立时，控制器输出 `o_dw_fold_fire = 1`，直接保持 `DW_EXECUTE` 状态并同步推进输出位置 `(ox, oy)` 与抽头归零，免去像素间跳转 `DW_FINISH` 的 1 拍气泡。
2. **S8 空间与全局池化流水化**：S8 空间池化（`pool_win_pipe`）自 `OUTPUT_INIT` 直接进入 `DW_EXECUTE`；S8 全局池化（`global_pool_pipe`）在 `EXECUTE` 状态内直接连续步进通道组与像素计数；同时通过 `is_fast_avg_taps` / `is_fast_avg_taps_p1` 预判奇数与 2 的幂次分母（`valid_taps_fast_q`），命中时从 `QUANT_INIT` 直接转入 `DW_FINISH` 经 `vec_requant` 4 通道倒数乘法快速写回。
3. **18 位窄坐标与 5 位窗口计数**：将 `o_input_x/y`、`o_input_origin_x/y`、`o_fetch_x/y`、`o_fetch_origin_x/y` 及 `i_coordinate_step_o_value[8]` 由 34 位有符号整数收窄为 18 位有符号整数；`o_window_received` 收窄为 5 位；`write_total_q` 收窄为 `p_write_total_w`（`p_tile=16` 时为 7 位）。
4. **控制与数据复位分离及译码解耦**：仅对 6 位状态机 `state`、16 个预译码状态标志、加载类型、缓冲槽位指针及有效位保留异步复位（FDCE 仅 66 个）；配置载荷 `c`、坐标、偏移及各类计数器全部移入无异步复位 `always_ff @(posedge clk)` 块映射到 FDRE。同时将 6 位 `next_state` 与 16 个预译码标志解耦，消除 55 路并行次态译码锥，并预寄存 `active_m1_q`、`active_mpe_q`、`active_gt_pe_q` 替代 5 位 `<` 比较器。
5. **`vector_config_check` 瘦身**：用 32 位 `*_bytes_val` 与 1 位溢出标志 `*_bytes_ovf` 替代 3 组 64 位寄存器；在 `IDLE` 与 `CALCULATE` 复用单颗 16×16 乘法器（通过 `mul_high_step` 完成 32×16 拆分乘法）；纯数据与区间寄存器全部移出异步复位块。

### `vector_engine_control` 端口表

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 提供控制器工作时钟。 |
| `rst_n` | 输入 | 1 | 提供低有效异步复位。 |
| `i_start` | 输入 | 1 | 提交新的向量任务。 |
| `i_cfg` | 输入 | `$bits(vector_engine_cfg_t)` | 提供待接收的任务配置。 |
| `i_s16_pool_active` | 输入 | 1 | 指示当前任务启用 16 位空间池化通路。 |
| `i_s16_pool_allow` | 输入 | 1 | 指示 16 位空间池化前端允许本拍消费。 |
| `i_s16_pool_fault` | 输入 | 1 | 报告 16 位空间池化控制器或写回故障。 |
| `i_s16_pool_done` | 输入 | 1 | 指示当前像素 16 位空间池化写回完成。 |
| `i_s16_pool_backend_busy` | 输入 | 1 | 指示 16 位空间池化写回后端处于忙状态。 |
| `o_ready` | 输出 | 1 | 指示控制器可接收任务。 |
| `o_done_valid` | 输出 | 1 | 指示任务完成响应有效。 |
| `i_done_ready` | 输入 | 1 | 指示调用方接收完成响应。 |
| `o_error` | 输出 | 2 | 提供任务错误编码（`2'b01` 配置错误，`2'b10` 运行期错误）。 |
| `o_dma_cfg_valid` | 输出 | 1 | 指示 DMA 读取配置有效。 |
| `i_dma_cfg_ready` | 输入 | 1 | 指示 DMA 可接收配置。 |
| `i_win_rsp_last` | 输入 | 1 | 指示窗口请求的末次响应。 |
| `i_win_busy` | 输入 | 1 | 指示窗口前端存在未完成请求。 |
| `i_storage_error` | 输入 | 1 | 报告共享操作数存储错误。 |
| `o_rd_req` | 输出 | 1 | 请求共享 DMA 读取资源。 |
| `i_rd_granted` | 输入 | 1 | 指示共享 DMA 已授权读取。 |
| `i_rd_done` | 输入 | 1 | 指示当前 DMA 读取完成。 |
| `i_rd_error` | 输入 | 1 | 报告当前 DMA 读取错误。 |
| `i_rd_raw_data` | 输入 | `p_bus_width` | 提供 DMA 原始总线数据。 |
| `i_rd_raw_valid` | 输入 | 1 | 指示 DMA 原始数据有效。 |
| `i_wr_done` | 输入 | 1 | 指示当前 DMA 写入完成。 |
| `i_wr_error` | 输入 | 1 | 报告当前 DMA 写入错误。 |
| `o_read_done_q` | 输出 | 1 | 提供寄存的 DMA 读取完成状态。 |
| `o_read_error_q` | 输出 | 1 | 提供寄存的 DMA 读取错误状态。 |
| `o_write_response_done_q` | 输出 | 1 | 提供寄存的 DMA 写入完成状态。 |
| `o_write_response_error_q` | 输出 | 1 | 提供寄存的 DMA 写入错误状态。 |
| `o_state` | 输出 | 6 | 提供当前控制器状态编码。 |
| `o_state_failed` | 输出 | 1 | 指示控制器正在处理任务错误。 |
| `o_state_compute_commit` | 输出 | 1 | 指示当前计算结果提交阶段。 |
| `o_state_pool_store` | 输出 | 1 | 指示池化结果保存阶段。 |
| `o_state_dw_execute` | 输出 | 1 | 指示深度卷积或流水化 S8 空间池化计算发射阶段。 |
| `o_state_weight_read_phase` | 输出 | 1 | 指示当前阶段允许准备权重读取。 |
| `o_state_weight_zero_address` | 输出 | 1 | 指示当前阶段读取首核位置权重。 |
| `o_state_output_init` | 输出 | 1 | 指示当前输出分块初始化。 |
| `o_state_vector_init` | 输出 | 1 | 指示当前向量分块初始化。 |
| `o_state_dw_finish` | 输出 | 1 | 指示深度卷积或快速平均池化输出位置完成阶段。 |
| `o_dw_fold_fire` | 输出 | 1 | 指示 S8 深度卷积或快速空间池化末核位折叠推进脉冲。 |
| `o_window_fetch_phase` | 输出 | 1 | 指示当前状态允许窗口预取。 |
| `o_state_soft_lut_read` | 输出 | 1 | 指示当前正在读取 Softmax 指数表。 |
| `o_state_pool_read` | 输出 | 1 | 指示当前正在读取全局池化输入。 |
| `o_load_kind` | 输出 | 3 | 指定当前 DMA 加载数据类型。 |
| `o_load_read_select` | 输出 | 6 | 选择各类读取来源。 |
| `o_c` | 输出 | `$bits(vector_engine_cfg_t)` | 提供保存的任务配置。 |
| `o_spatial` | 输出 | 1 | 指示深度卷积或空间池化任务。 |
| `o_depthwise` | 输出 | 1 | 指示深度卷积任务。 |
| `o_binary_vector` | 输出 | 1 | 指示任务需要两路向量输入。 |
| `o_add_s8` | 输出 | 1 | 指示量化向量加法任务（S8 或 S16）。 |
| `o_softmax_s8` | 输出 | 1 | 指示八位 Softmax 任务。 |
| `o_byte_output` | 输出 | 1 | 指示结果按八位元素写回。 |
| `o_avg_pool` | 输出 | 1 | 指示平均池化任务。 |
| `o_max_pool` | 输出 | 1 | 指示最大值池化任务。 |
| `o_min_pool` | 输出 | 1 | 指示最小值池化任务。 |
| `o_vector_max` | 输出 | 1 | 指示向量最大值计算。 |
| `o_vector_min` | 输出 | 1 | 指示向量最小值计算。 |
| `o_vector_hadamard` | 输出 | 1 | 指示向量逐元素乘法。 |
| `i_channels` | 输入 | 32 | 提供空间任务的通道总数。 |
| `o_position` | 输出 | 32 | 提供当前线性输出位置。 |
| `o_position_is_last` | 输出 | 1 | 指示当前输出位置是任务末项。 |
| `o_channel_base` | 输出 | 16 | 提供当前分块首通道。 |
| `o_active` | 输出 | `p_active_count_w` | 提供当前分块有效元素数。 |
| `o_active_lane_mask` | 输出 | `p_tile` | 标记当前分块的有效通道。 |
| `o_taps` | 输出 | `p_tap_count_w` | 提供核或池化窗口位置总数。 |
| `o_ox` | 输出 | 16 | 提供当前输出横坐标。 |
| `o_oy` | 输出 | 16 | 提供当前输出纵坐标。 |
| `i_fetch_ox_next` | 输入 | 16 | 提供下一预取输出横坐标。 |
| `i_ox_next` | 输入 | 16 | 提供下一计算输出横坐标。 |
| `i_oy_next` | 输入 | 16 | 提供下一计算输出纵坐标。 |
| `o_kx` | 输出 | `p_tap_count_w` | 提供当前核横坐标。 |
| `o_kernel_last_column` | 输出 | `p_tap_count_w` | 提供核末列坐标。 |
| `o_tap` | 输出 | `p_tap_count_w` | 提供当前计算核位置。 |
| `o_load_tap` | 输出 | `p_tap_count_w` | 提供 DMA 权重加载核位置。 |
| `o_valid_taps` | 输出 | `p_tap_count_w` | 提供已累计的有效窗口位置数。 |
| `o_vector_offset` | 输出 | 32 | 提供当前向量分块元素偏移。 |
| `i_channel_remaining` | 输入 | 32 | 提供剩余空间通道数。 |
| `i_channel_next` | 输入 | 16 | 提供下一分块首通道。 |
| `i_channel_has_more` | 输入 | 1 | 指示当前分块后仍有空间通道。 |
| `i_vector_next_active` | 输入 | `p_active_count_w` | 提供下一向量分块有效元素数。 |
| `i_vector_has_more` | 输入 | 1 | 指示当前分块后仍有向量元素。 |
| `o_compute_index` | 输出 | `p_tile_index_w` | 提供当前计算组首元素索引。 |
| `o_quant_index` | 输出 | `p_tile_index_w` | 提供串行量化元素索引。 |
| `o_reduce_index` | 输出 | `p_tile_index_w` | 提供串行归约元素索引。 |
| `o_compute_pool_group` | 输出 | `p_pool_group_count` | 选择当前池化并行计算组。 |
| `i_compute_group_last_q` | 输入 | 1 | 提供保存的计算组末项条件。 |
| `i_pool_pixel_has_more_q` | 输入 | 1 | 提供保存的池化后续像素条件。 |
| `o_fetch_tap_offset` | 输出 | 32 | 提供预取核位置的通道偏移。 |
| `o_position_offset` | 输出 | 32 | 提供当前输出位置字节偏移。 |
| `o_pool_byte_offset` | 输出 | 32 | 提供池化批次字节偏移。 |
| `i_fetch_position_next` | 输入 | 32 | 提供下一预取线性输出位置。 |
| `i_fetch_tap_offset_next` | 输入 | 32 | 提供下一预取核位置通道偏移。 |
| `i_position_offset_next` | 输入 | 32 | 提供下一输出位置字节偏移。 |
| `i_pool_byte_offset_next` | 输入 | 32 | 提供下一池化批次字节偏移。 |
| `i_vector_offset_next` | 输入 | 32 | 提供下一向量分块元素偏移。 |
| `i_weight_row_last_fire` | 输入 | 1 | 指示权重返回结束当前核位置。 |
| `i_parameter_row_last_fire` | 输入 | 1 | 指示参数返回结束当前数组行。 |
| `i_parameter_three_rows` | 输入 | 1 | 指示偏置、乘数及移位可由三行读取。 |
| `i_parameter_two_rows` | 输入 | 1 | 指示乘数及移位可由两行读取。 |
| `i_weight_tap_nxt` | 输入 | `p_tap_count_w` | 提供当前核位置加一。 |
| `i_weight_tap_after_next` | 输入 | `p_tap_count_w` | 提供当前核位置加二。 |
| `o_weight_prefetch_q` | 输出 | `p_tap_count_w` | 提供保存的下一权重预取位置。 |
| `i_tap_last_wide` | 输入 | 1 | 指示扩展位宽比较得到核末项。 |
| `o_tap_last_modulo` | 输出 | 1 | 提供随核位置保存的末项标志。 |
| `i_tap_last_config` | 输入 | 1 | 提供新配置核元素数的末项条件。 |
| `i_tap_last_zero` | 输入 | 1 | 指示核位置归零后即为末项。 |
| `i_tap_last_increment` | 输入 | 1 | 指示核位置递增后成为末项。 |
| `o_pe_op` | 输出 | 3 | 提供计算单元的操作码。 |
| `o_add_vec_step` | 输出 | 5 | 提供并行 `ADD_S8`/`ADD_S16` 当前流水步数。 |
| `o_reduce_acc` | 输出 | 有符号 32 位 | 提供保存的串行累计值或极值。 |
| `i_reduce_next` | 输入 | 有符号 32 位 | 提供归约单元的下一结果。 |
| `o_input_y` | 输出 | 有符号 18 位 | 提供当前输入纵坐标。 |
| `o_input_x` | 输出 | 有符号 18 位 | 提供当前输入横坐标。 |
| `o_input_origin_x` | 输出 | 有符号 18 位 | 提供输出窗口起点横坐标。 |
| `o_input_origin_y` | 输出 | 有符号 18 位 | 提供输出窗口起点纵坐标。 |
| `i_param_bad` | 输入 | 1 | 指示运行参数或地址检查错误。 |
| `i_dw_in_bounds` | 输入 | 1 | 指示采样坐标在输入图像范围内。 |
| `i_output_last_column` | 输入 | 16 | 提供输出图像末列坐标。 |
| `i_global_pool` | 输入 | 1 | 指示池化窗口覆盖整个输入图像。 |
| `i_kernel_count` | 输入 | 64 | 提供检查后的核或窗口位置数。 |
| `i_position_count` | 输入 | 64 | 提供检查后的输出空间位置数。 |
| `i_config_check_ready` | 输入 | 1 | 指示配置检查器可接收任务。 |
| `i_config_check_done` | 输入 | 1 | 指示配置检查完成。 |
| `i_config_check_error` | 输入 | 1 | 指示配置检查失败。 |
| `i_dw_issue_fire` | 输入 | 1 | 指示本拍接收深度卷积或流水池化乘加输入。 |
| `i_dw_group_last` | 输入 | 1 | 指示输入为末通道组。 |
| `i_dw_tap_advance` | 输入 | 1 | 指示推进核位置。 |
| `i_dw_snapshot_fire` | 输入 | 1 | 指示保存完整输出快照。 |
| `i_dw_group_pending` | 输入 | 1 | 指示仍有通道组或折叠快照待完成。 |
| `i_dw_work_pending` | 输入 | 1 | 指示计算或共享量化仍有待处理工作。 |
| `o_write_origin` | 输出 | 32 | 提供当前结果分块写回起始地址。 |
| `o_write_total` | 输出 | 32 | 提供当前结果分块写回字节数。 |
| `i_writeback_ready` | 输入 | 1 | 指示写回队列可接收请求。 |
| `i_writeback_done` | 输入 | 1 | 指示当前结果写回完成。 |
| `i_writeback_error` | 输入 | 1 | 报告当前结果写回错误。 |
| `i_writeback_busy` | 输入 | 1 | 指示结果写回仍在进行。 |
| `o_avg_negative` | 输出 | 1 | 指示串行平均池化累计值为负。 |
| `i_avg_power_two` | 输入 | 1 | 指示串行平均池化除数为二的整数次幂。 |
| `i_avg_done` | 输入 | 1 | 指示串行平均池化除法完成。 |
| `o_input_range_mode` | 输出 | 1 | 选择 DMA 输入张量读取范围模式。 |
| `o_read_bank` | 输出 | 2 | 指定当前计算读取的输入槽。 |
| `o_wf_bank` | 输出 | 2 | 指定窗口预取分配的输入槽。 |
| `i_input_bank_mask` | 输入 | 2 | 提供输入槽号循环推进掩码。 |
| `i_input_ready` | 输入 | 4 | 指示四个输入槽的数据就绪状态。 |
| `i_input_reserved` | 输入 | 4 | 指示四个输入槽的请求预留状态。 |
| `i_input_drain_ready` | 输入 | 1 | 指示输入、共享存储及写回已排空。 |
| `o_window_received` | 输出 | 5 | 提供当前窗口已接收元素数。 |
| `i_window_count_o_sum` | 输入 | 5 | 提供计入本拍通道后的接收总数。 |
| `i_window_response_fire` | 输入 | 1 | 指示本拍接收窗口响应。 |
| `i_window_request_fire` | 输入 | 1 | 指示本拍提交窗口请求。 |
| `i_window_fetch_advance` | 输入 | 1 | 指示窗口预取扫描可推进。 |
| `i_window_response_fault` | 输入 | 1 | 指示窗口错误或接收数量不符。 |
| `o_fetch_position` | 输出 | 32 | 提供预取线性输出位置。 |
| `o_fetch_position_valid` | 输出 | 1 | 指示当前预取位置尚未到达输出空间末尾。 |
| `o_fetch_ox` | 输出 | 16 | 提供预取输出横坐标。 |
| `o_fetch_x` | 输出 | 有符号 18 位 | 提供预取输入横坐标。 |
| `o_fetch_y` | 输出 | 有符号 18 位 | 提供预取输入纵坐标。 |
| `o_fetch_origin_x` | 输出 | 有符号 18 位 | 提供预取窗口起点横坐标。 |
| `o_fetch_origin_y` | 输出 | 有符号 18 位 | 提供预取窗口起点纵坐标。 |
| `i_coordinate_step_o_value` | 输入 | 18 位 × 8 | 提供八个并行坐标步进候选。 |
| `i_next_window_valid_q` | 输入 | 1 | 提供保存的下一窗口有效条件。 |
| `i_next_window_x` | 输入 | 有符号 18 位 | 提供下一窗口输入横坐标。 |
| `i_next_window_y` | 输入 | 有符号 18 位 | 提供下一窗口输入纵坐标。 |
| `i_kernel_column_end` | 输入 | 1 | 指示当前核横坐标到达末列。 |
| `i_padding_x_negative` | 输入 | 16 | 提供横向填充取负的低 16 位。 |
| `i_padding_y_negative` | 输入 | 16 | 提供纵向填充取负的低 16 位。 |
| `i_soft_ready` | 输入 | 1 | 指示 Softmax 计算器可接收任务。 |
| `i_soft_done` | 输入 | 1 | 指示 Softmax 计算完成。 |
| `i_soft_error` | 输入 | 2 | 提供 Softmax 错误状态。 |
| `i_soft_lut_req_valid` | 输入 | 1 | 指示 Softmax 指数查表请求有效。 |
| `i_soft_lut_index` | 输入 | 8 | 提供当前 Softmax 查表索引。 |
| `o_soft_lut_index_q` | 输出 | 8 | 提供保存的 Softmax 查表索引。 |
| `o_soft_lut_data` | 输出 | 32 | 提供保存的 DMA 指数表数据。 |
| `o_pool_taps_remaining` | 输出 | `p_tap_count_w` | 提供尚需读取的池化窗口位置数。 |
| `o_pool_pixels` | 输出 | `p_input_index_w+1` | 提供当前池化批次像素数。 |
| `o_pool_received` | 输出 | `p_input_index_w+1` | 提供池化批次已接收元素数。 |
| `o_pool_pixel` | 输出 | `p_input_index_w+1` | 提供当前池化运算的像素索引。 |
| `o_pool_elements` | 输出 | `p_input_index_w+1` | 提供当前池化批次所需元素总数。 |
| `i_pool_next_elements` | 输入 | `p_input_index_w+1` | 提供下一池化批次所需元素数。 |
| `i_pool_next_pixels` | 输入 | `p_input_index_w+1` | 提供下一池化批次像素数。 |
| `o_pool_input_index` | 输出 | `p_input_index_w+1` | 提供池化计算在输入缓存中的首元素。 |
| `o_pool_row_remaining` | 输出 | `p_input_index_w+1` | 提供当前池化读取行剩余字节数。 |
| `i_pool_response_fire` | 输入 | 1 | 指示本拍接收池化输入数据。 |
| `i_pool_beat_count` | 输入 | `p_bus_shift+1` | 提供本拍池化返回有效元素数。 |
| `i_pool_read_complete_saved` | 输入 | 1 | 提供保存的池化读取完整条件。 |
| `i_position_next` | 输入 | 32 | 提供当前输出位置加一。 |
| `i_write_origin_next` | 输入 | 32 | 提供下一写回起始字节地址。 |
| `i_serial_acc_read_data` | 输入 | 有符号 32 位 | 提供串行计算或量化操作的累计值。 |
| `i_zo_vpu_mode` | 输入 | 2 | 指定片上零阶优化模式（`2'b01` 为 `zo_ema`，`2'b10` 为 `zo_upd`）。 |
| `o_zo_ema` | 输出 | 1 | 指示当前处于零阶优化 EMA 与 L1 范数阶段。 |
| `o_zo_upd` | 输出 | 1 | 指示当前处于零阶优化权重更新阶段。 |

![控制器任务接收与完成握手示例](../figures/conv-vector/timing/task-handshake.png)

图中的 `start`、`ready`、`done_valid`、`done_ready` 分别对应本模块的 `i_start`、`o_ready`、`o_done_valid`、`i_done_ready`。断裂符号表示执行期间省略了可变数量的周期；完成信息保持至上升沿接收。图源及输出：[JSON5](../figures/conv-vector/timing/task-handshake.json5)、[SVG](../figures/conv-vector/timing/task-handshake.svg)、[HTML](../figures/conv-vector/timing/task-handshake.html)。

## 控制辅助模块

### `vector_engine_error_select`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_local` | 输入 | 2 | 提供本地错误编码。 |
| `i_idle` | 输入 | 1 | 指示控制器处于接收任务状态。 |
| `i_start` | 输入 | 1 | 指示开始接收新任务。 |
| `i_override` | 输入 | 1 | 指示需要优先记录的错误。 |
| `o_next` | 输出 | 2 | 输出下一拍错误编码。 |

`i_local[1:0]` 为本地错误编码，`i_idle` 与 `i_start` 表示空闲时接收新任务，`i_override` 为高优先级错误。输出 `o_next` 默认为 `i_local`；空闲时启动任务将其设为 `2'b00`；`i_override` 有效时设为 `2'b10`，优先于启动清零。该模块为组合逻辑。

### `vector_tap_update_select`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_state` | 输入 | 6 | 提供当前向量执行状态。 |
| `i_config_done` | 输入 | 1 | 指示配置检查完成。 |
| `i_config_error` | 输入 | 1 | 指示配置检查错误。 |
| `i_dw_advance` | 输入 | 1 | 指示深度卷积推进核位置。 |
| `i_tap_last_modulo` | 输入 | 1 | 指示当前深度卷积核位置为末项。 |
| `i_dw_snapshot` | 输入 | 1 | 指示深度卷积输出快照已接收。 |
| `i_position_more` | 输入 | 1 | 指示当前通道组仍有输出位置。 |
| `i_output_column_last` | 输入 | 1 | 指示当前输出位置处于行末列。 |
| `i_compute_group_last` | 输入 | 1 | 指示当前计算组为末组。 |
| `i_global_pool` | 输入 | 1 | 指示当前任务为全局池化。 |
| `i_spatial` | 输入 | 1 | 指示当前任务采用空间窗口。 |
| `i_tap_last_wide` | 输入 | 1 | 指示普通空间计算处于末核位置。 |
| `o_weight_select` | 输出 | 3 | 独热选择权重配置初值、核初值或下一核位置。 |
| `o_y_select` | 输出 | 3 | 独热选择原始、下一行或下一核纵坐标。 |

`i_state` 为 `vector_engine_control_pkg::state_t` 状态；`i_config_done`、`i_config_error` 表示配置检查结果；`i_dw_advance`、`i_tap_last_modulo`、`i_dw_snapshot` 控制深度卷积与流水池化推进；`i_position_more`、`i_output_column_last`、`i_compute_group_last`、`i_global_pool`、`i_spatial`、`i_tap_last_wide` 描述输出位置和普通空间运算条件。组合输出 `o_weight_select[2:0]` 依次选择配置初值、核初值、下一核位置；`o_y_select[2:0]` 依次选择原始纵坐标、下一行纵坐标、下一核纵坐标。
