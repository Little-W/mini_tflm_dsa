# 权重加载器

![权重加载器实例连接](../figures/loaders/kernel-instances.png)

可编辑图源：[kernel-instances.drawio](../figures/loaders/kernel-instances.drawio)。缓冲器输出的 `weight_data_valid` 经过顶层条件门控后反馈给控制器，`weight_sending_done` 经过顶层寄存一级后反馈给控制器，而发送启动信号则直接连接至缓冲器。

## 模块功能与接口说明

权重加载器 `kernel_loader` 内部包含控制器 `u_ctrl`（模块名 `kernel_loader_ctrl`）与多槽缓冲器 `u_buf`（模块名 `kernel_loader_buffer`）。控制器负责生成权重分块的遍历顺序与 DMA 请求描述符，缓冲器负责缓存从外部存储器读入的矩阵分块，并按脉动阵列所需的对角扫描次序连续发送权重数据。顶层模块同时包含需求描述符比对逻辑、后台预取状态管理、DMA 返回行组装逻辑以及在线零阶优化扰动注入通路。在输入驻留卷积模式下，加载器可通过配置信号 `cfg_im2col` 从共享 DMA 的图像展开前端接收展开后的特征块。

矩阵引擎 `npu_matrix_engine` 在权重驻留模式下将右操作数零点 `i_rhs_zp` 送入 `rhs_zp` 端口，在输入驻留模式下将左操作数零点 `i_lhs_zp` 送入该端口。权重加载器将该有符号零点参数记录在描述符内部，并通过 `ext_dma_lhs_zp` 传递至共享读 DMA。在线性块 DMA 的数据解包阶段，每个有效元素均与该参数的低 16 位按输出数据位宽相加；图像展开通路的零点处理则由图像展开前端完成。

各端口的方向、位宽与详细定义见 [kernel_loader 完整端口表](kernel-ports.md#kernel_loader)。

## 面积与控制逻辑瘦身设计

结合当前寄存器传输级源代码，`kernel_loader`、`kernel_loader_ctrl` 与 `kernel_loader_buffer` 围绕触发器开销、控制集分裂与关键路径深度实施了以下六项瘦身优化：

1. **控制域与数据路径异步复位拆分**：在 `kernel_loader_ctrl` 中，异步低有效复位（`negedge rst_n`）仅保留在四态主状态机（`S_IDLE`、`S_INIT`、`S_RUN`、`S_DONE`）以及约 25 个单比特边界与握手标志触发器上；所有地址寄存器、步长寄存器与遍历计数器（`load_tile_row`、`load_col_in_group`、`dma_address_q`、`group_base_addr`、`row_base_address_q` 等）均移除异步复位端，改在 `S_IDLE` 与 `S_INIT` 阶段同步初始化，减少 1,000 个以上带异步清除端的触发器（FDCE）并消除控制集分裂。
2. **二位饱和在途计数与预计算边界标志**：控制器使用 2 位饱和计数器 `issued_sat_q`（取值 `0`、`1`、`2`）替代宽位宽的已发射分块计数器，并在初始化阶段预先计算 `tile_rows_total_m2`、`current_group_width_m2` 等减 2 边界量以及 `*_saved_q` 边界标志，压缩运行态的比较组合逻辑深度。
3. **无进位三元加法比较与移位相加步长**：顶层模块使用无进位三元加法比较器（`col_cmp_*`、`row_cmp_*`），通过按位全加和与移位进位的同或归约直接判定 `(a + b) == c`，避免产生长进位链。分组步长辅助模块 `kernel_group_step` 针对 1 至 1024 范围内的 2 的幂次复用因子采用纯移位实现，针对 25 倍采用 `(i_step << 4) + (i_step << 3) + i_step` 实现。
4. **双逻辑槽映射三物理槽与单比特显式分支**：在 `kernel_loader_buffer` 中，2 个逻辑装载槽（`wr_slot`、`rd_slot`）映射到 3 个物理存储槽（`slot_storage[0]`、`slot_storage[1]` 与 `active_storage`），读出物理槽与写入物理槽在任意时刻严格不相交。代码将原有的动态 2 位槽位数组索引替换为显式的单比特分支（`if (wr_slot)`、`if (row_slot_q)`、`if (done_slot_q)` 与 `if (rd_slot)`），将寄存器到寄存器的逻辑深度从 14 级压缩至 12 级，减少 24 个进位链单元（CARRY4）。
5. **消除写冲突转发与大位宽无效复位**：由于三个物理存储槽读写严格隔离，缓冲器内按列生成的存储实例 `u_column`（模块名 `regfile`）固定配置 `.p_no_change_collision(1'b1)`，并在 `SIZE == 16 && DATA_WIDTH == 16` 时配置 `.p_asic_force_sram(1'b1)`，省去读写冲突旁路与写缓冲寄存器。同时，宽位宽行数据寄存器 `row_data_vec_q` 仅在 `row_valid == 1` 时使能采样且不带同步复位，消除 256 位总线的无效翻转与高扇出复位网络。
6. **LCV-QZO 与 ORCA-QZO 在线权重扰动通路**：顶层模块集成零阶优化在线扰动端口（`i_zo_perturb_en`、`i_zo_seed_load`、`i_zo_rwh_en`、`i_zo_num_classes[3:0]`、`i_zo_h_idx[5:0]`、`i_zo_coord_en`、`i_zo_mu_sel`、`i_zo_lfsr_z[SIZE-1:0]` 与 `o_zo_lfsr_step`），在 DMA 组装完整权重行提交至 `u_buf` 之前完成实时扰动注入。该通路支持两种模式：一是 RWH 随机 ±1 扰动并饱和钳位至 `[-127, 127]`；二是 SC-BCGE+ 单列坐标扰动，通过 `i_zo_mu_sel` 选择扰动步长 `μ = 4` 或 `μ = 2` 并在数值边界执行反射处理。

## 工作行为与时序流程

当权重加载器处于空闲状态并接收到 `init_cfg` 脉冲后，顶层状态机转入初始化状态，并在随后的 `TOP_INIT` 周期采样全部矩阵配置参数。当装载请求信号与仲裁授予信号 `load_weight_granted` 同时有效时，加载器启动共享读 DMA 并向 `u_buf` 分配一个逻辑装载槽；如果当前需求描述符命中已完成或正在提交的预取分块，加载器直接完成本次加载而无需重复访问外部存储器。

外部 DMA 返回的字节数据按有效通道组装为完整矩阵行；若在线扰动功能开启，组装完成的行数据经过 QZO 扰动逻辑后再送入缓冲器。最后一行数据与分块完成标记经过同一级寄存器对齐后提交至缓冲器。当外部触发 `send_weight_trigger` 且 `weight_data_valid` 有效时，发送流程启动。缓冲器在采样发送请求的下一个时钟周期进入 `send_pending`（完成物理槽位交换并释放逻辑装载槽），再下一个时钟周期进入 `send_prefetch`（读取首个对角线列 `read_column = SIZE - 1`），随后按每周期 1 组的速率连续输出 `SIZE` 组权重数据。加载器顶层对 `weight_out`、`store_weight_req` 与 `weight_sending_done` 再增加 1 级输出寄存器以保证对外时序收敛。拉高 `cache_flush` 将清空槽位有效标记与全部调度状态。

### 权重缓冲器发送时序

![权重发送时序](../figures/loaders/kernel_send_timing.png)

可编辑图源：[WaveJSON 源文件](../figures/loaders/kernel_send_timing.json5) · [SVG](../figures/loaders/kernel_send_timing.svg)。

该波形以 `kernel_loader_buffer`、`SIZE = 2`、队首分块已装载完成且无清除或丢弃请求为例。缓冲器在第 2 个刻度的时钟上升沿采样 `send_start && weight_data_valid`，随后依次经过 1 拍 `send_pending` 与 1 拍 `send_prefetch`，在第 4 个刻度之后连续输出 2 组权重，并在第 2 组输出同拍拉高 `weight_sending_done`。图中展示的是缓冲器内部信号，顶层模块会对输出端口额外寄存 1 个时钟周期；队首分块就绪时刻与启动前的等待长度由外部仲裁和计算进度决定。

## 内部组成模块清单

顶层文件 `kernel_loader.sv` 合并了 8 个纯组合及窄位宽辅助子模块，旧版未实例化的 `kernel_column_position` 与 `kernel_count_compare` 已从当前源代码中移除。各模块端口与功能如下表所示：

| 模块名称 | 主要输入与输出信号 | 功能行为与时序特征 |
| :--- | :--- | :--- |
| `kernel_loader_ctrl` | 输入 `cfg_*`、加载授予与完成标记、发送触发及缓冲状态；输出 `load_weight_req`、`dma_*`、`buf_*`、`ctrl_all_done` | 执行四态控制（`S_IDLE`、`S_INIT`、`S_RUN`、`S_DONE`），按分块列、累加维度分块行、列组与重复组顺序遍历，使用 2 位饱和在途计数管理双槽并发装载。 |
| `kernel_loader_buffer` | 输入 `load_start`、`row_valid/row_slot/row_idx/row_data`、`load_done/done_slot`、`send_start`、`discard_head`；输出 `load_ready`、`load_slot_id`、`load_commit`、`weight_data_valid`、`weight_out` | 将 2 个逻辑装载槽映射到 3 个读写隔离的物理存储槽，发送启动时交换物理槽位；内部全部采用同步低有效复位。 |
| `kernel_burst_encode` | 输入 `i_columns`、`i_use16`、`i_tile_packed`；输出 `o_length_m1` | 组合逻辑计算每行传输拍数减 1；普通模式下若列数为零则输出零。 |
| `kernel_candidate_equal` | 输入 `i_current`、`i_saved`；输出 `o_equal` | 分组比较当前需求描述符与预取候选描述符的全部字段。 |
| `kernel_column_select4` | 输入 `i_select`、`i_data0` 至 `i_data3`；输出 `o_data` | 通过 2 位索引从 4 路列数据中选择输出，供对角发送旋转网络使用。 |
| `kernel_completion_check` | 输入 `i_pending_loads`、`i_pending_sends`、`i_issued_zero`、`i_issued_one`、`i_all_loads_done`、`i_all_loads_issued`、`i_load_done`；输出 `o_complete` | 判定当前发送完成事件是否已覆盖全部已发射装载分块，处理定宽计数回绕。 |
| `kernel_group_step` | 输入 `i_step`、`i_reuse`；输出 `o_product` | 针对 2 的幂次（至 1024）与 25 倍采用移位或移位相加生成分组步长，未列出的系数按 1 倍处理。 |
| `kernel_request_idle` | 输入 `i_request`、`i_granted`、`i_quiescent`；输出 `o_start`、`o_idle` | 组合产生请求启动信号 `o_start`，并在判定空闲时排除当前周期新接收的请求。 |
| `kernel_traversal_count` | 输入 `i_column`、`i_group`、`i_group_limit`、`i_repeat`、`i_repeat_limit`；输出 `o_column_next`、`o_group_last`、`o_repeat_last` | 并行计算下一列索引以及列组、重复组的末项边界标志。 |
| `kernel_count_increment` | 输入 `i_value`；输出 `o_next` | 组合逻辑执行定宽加 1，到达最大值后自然回绕。 |

## 控制器状态转换与缓冲器发送流程

![kernel_loader_ctrl 状态转换](../figures/loaders/kernel_ctrl-states.png)

可编辑图源：[kernel_ctrl-states.drawio](../figures/loaders/kernel_ctrl-states.drawio) · [SVG](../figures/loaders/kernel_ctrl-states.svg)。该图展示 `clear = 0` 时的四态状态机转换条件；当 `clear = 1` 时，控制器关闭全部装载请求与完成输出，并在下一个时钟上升沿返回 `S_IDLE`。

![kernel_loader_ctrl 装载与发送条件](../figures/loaders/kernel_ctrl-requests.png)

可编辑图源：[kernel_ctrl-requests.drawio](../figures/loaders/kernel_ctrl-requests.drawio) · [SVG](../figures/loaders/kernel_ctrl-requests.svg)。在 `S_RUN` 状态下，装载请求条件与发送启动条件可以同时成立，分别驱动共享读 DMA 与缓冲器输出端。控制器调用 `u_traversal_count` 与 `u_completion` 生成遍历边界与任务结束标志；当计数位宽与寄存器位宽均不小于 11 位时，采用 `u_group_step` 的输出作为分组步长。

![kernel_loader_buffer 权重发送过程](../figures/loaders/kernel-buffer-send-flow.png)

可编辑图源：[kernel-buffer-send-flow.drawio](../figures/loaders/kernel-buffer-send-flow.drawio) · [SVG](../figures/loaders/kernel-buffer-send-flow.svg)。在复位信号与 `cache_flush` 均无效的前提下，`send_fire` 在时钟上升沿置位 `send_pending`，下一拍完成物理槽位交换并置位 `send_prefetch`；`emit_fire` 对应的权重输出与发送结束判定发生在同一时钟上升沿。发送完成事件 `send_complete_event` 要求 `emit_fire` 为高电平，并且满足 `SIZE = 1` 或者已经越过预取拍且 `emit_col_idx = 0`。当阵列边长 `SIZE` 为 2 的幂次时，旋转网络由 `u_select` 分层选通；其他边长下采用直接数组索引选择。
