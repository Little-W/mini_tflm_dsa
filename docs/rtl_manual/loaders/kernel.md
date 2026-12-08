# 权重加载器

![权重加载器实例连接](../figures/loaders/kernel-instances.png)

可编辑图源：[kernel-instances.drawio](../figures/loaders/kernel-instances.drawio) · [SVG](../figures/loaders/kernel-instances.svg)。缓冲器的 `weight_data_valid` 经顶层条件处理后反馈控制器，`weight_sending_done` 经顶层寄存后反馈；发送启动信号直接连接缓冲器。

### 功能与接口

`kernel_loader` 由 `u_ctrl` 的 `kernel_loader_ctrl` 生成遍历顺序和描述符，通过 `u_buf` 的 `kernel_loader_buffer` 保存矩阵块并按阵列所需的对角次序发送。顶层内部另有需求描述符比较、预取管理和 DMA 返回行组装。输入驻留卷积可以使用 `cfg_im2col` 从共享 DMA 接收图像展开块。

`npu_matrix_engine` 在权重驻留模式下将 `i_rhs_zp` 送入 `rhs_zp`，在输入驻留模式下将 `i_lhs_zp` 送入该端口。加载器将此有符号参数保存在描述符中，并经 `ext_dma_lhs_zp` 传给共享 DMA。在线性块 DMA 的数据解包路径中，每个有效元素与该参数的低 16 位按输出数据位宽相加；图像展开路径的数据处理由相应模块定义。

各信号的方向、位宽和作用见 [kernel_loader 完整端口表](kernel-ports.md#kernel_loader)。

### 行为与时序

空闲状态收到 `init_cfg` 后进入初始化状态，主要矩阵配置在随后 `TOP_INIT` 周期采样。请求与 `load_weight_granted` 同时有效时启动 DMA，并分配缓冲槽；需求命中已完成或正在提交的预取块时可直接完成加载。DMA 按有效通道组装完整行；最后一行和完成信息经过同一级寄存后提交。`send_weight_trigger && weight_data_valid` 启动发送，缓冲器在接收后的第二个周期输出首组权重，之后每周期输出一组；加载器顶层再对 `weight_out`、`store_weight_req` 和 `weight_sending_done` 寄存一级。`cache_flush` 清理槽位和调度状态。

#### 权重缓冲器发送时序

![权重发送时序](../figures/loaders/kernel_send_timing.png)

[WaveJSON 源文件](../figures/loaders/kernel_send_timing.json5) · [SVG](../figures/loaders/kernel_send_timing.svg) · [离线交互页面](../figures/loaders/kernel_send_timing.html)

此图以 `kernel_loader_buffer`、`SIZE=2`、队首已装载且没有清除或丢弃请求为例。第 2 个刻度的上升沿接收 `send_start && weight_data_valid`，随后依次经过 `send_pending` 和 `send_prefetch`；第 4 个刻度之后开始连续输出两组，第二组对应 `weight_sending_done`。这些是缓冲器内部信号，顶层对输出再寄存一级；队首准备及启动之前的等待时间由外部条件决定。

### 组成模块

| 模块 | 输入与输出 | 行为及时序 |
|---|---|---|
| `kernel_loader_ctrl` | `cfg_*`、加载授予和完成、发送触发及缓冲状态；输出 `load_weight_req`, `dma_*`, `buf_*`, `ctrl_all_done` | 遍历块列、累加维度块行、列组和重复组；请求被接收时更新描述符和计数。 |
| `kernel_loader_buffer` | `load_start`, `row_valid/row_slot/row_idx/row_data`, `load_done/done_slot`, `send_start`, `discard_head`；输出 `load_ready`, `load_slot_id`, `load_commit`, `weight_data_valid`, `weight_out` 等 | 两个逻辑装载槽对应三个物理存储槽，发送时交换物理槽；输入行和完成信息先寄存，再写入和提交。模块内部复位为同步低有效。 |
| `kernel_burst_encode` | `i_columns`, `i_use16`, `i_tile_packed` → `o_length_m1` | 组合计算每行传输拍数减一；普通模式列数为零时输出零。 |
| `kernel_candidate_equal` | `i_current`, `i_saved` → `o_equal` | 分组比较完整描述符字段。 |
| `kernel_column_position` | `i_group`, `i_offset`, `i_base` → `o_position` | 组合计算分组列位置，处理指定的截断与进位。本目录当前没有实例引用。 |
| `kernel_column_select4` | `i_select`, `i_data0` 至 `i_data3` → `o_data` | 二位索引选择四路列数据，供权重输出旋转使用。 |
| `kernel_completion_check` | `i_pending_loads`, `i_pending_sends`, `i_issued_zero`, `i_issued_one`, `i_all_loads_done`, `i_all_loads_issued`, `i_load_done` → `o_complete` | 检查当前发送完成后是否覆盖全部加载，包含定宽计数回绕。 |
| `kernel_group_step` | `i_step`, `i_reuse` → `o_product` | 按支持的复用系数形成定宽组步长（已知步长下 2 的幂次及 25 采用移位或移位相加，含未知位时保留乘法四态传播），未列出的系数取 1。 |
| `kernel_request_idle` | `i_request`, `i_granted`, `i_quiescent` → `o_start`, `o_idle` | `o_start` 为请求和授予的组合；空闲同时排除当周期新接收。 |
| `kernel_traversal_count` | `i_column`, `i_group`, `i_group_limit`, `i_repeat`, `i_repeat_limit` → `o_column_next`, `o_group_last`, `o_repeat_last` | 并行形成列递增和两个遍历边界。 |
| `kernel_count_increment` | `i_value` → `o_next` | 组合定宽加一，溢出回绕。 |
| `kernel_count_next_reaches` | `i_value`, `i_limit` → `o_reaches` | 比较定宽加一后的值是否达到或超过上界，考虑回绕。 |
| `kernel_count_compare` | `i_lhs`, `i_rhs` → `o_ge` | 分组无符号比较，大于或等于时输出有效。本目录当前没有实例引用。 |

### 权重加载器控制与缓冲结构

![kernel_loader_ctrl 状态转换](../figures/loaders/kernel_ctrl-states.png)

[状态图源](../figures/loaders/kernel_ctrl-states.drawio) · [SVG](../figures/loaders/kernel_ctrl-states.svg)。图示 `clear=0` 的状态转换；`clear=1` 时请求和完成输出被关闭，控制器在上升沿返回 `S_IDLE`。

![kernel_loader_ctrl 装载与发送条件](../figures/loaders/kernel_ctrl-requests.png)

[条件图源](../figures/loaders/kernel_ctrl-requests.drawio) · [SVG](../figures/loaders/kernel_ctrl-requests.svg)。`S_RUN` 中两组组合条件可以同时成立，分别控制装载请求和发送启动。控制器使用 `u_traversal_count` 和 `u_completion` 形成遍历和任务完成相关结果；`u_group_step` 的乘积在计数位宽与寄存器位宽均不小于 11 时参与组步长选择。

![kernel_loader_buffer 权重发送过程](../figures/loaders/kernel-buffer-send-flow.png)

[发送过程图源](../figures/loaders/kernel-buffer-send-flow.drawio) · [SVG](../figures/loaders/kernel-buffer-send-flow.svg)。图示复位和 `cache_flush` 均无效时的发送过程：`send_fire` 被采样的上升沿置位 `send_pending`，下一上升沿交换物理槽位并置位 `send_prefetch`；`emit_fire` 对应的输出与完成判断发生在同一上升沿。`send_complete_event` 要求 `emit_fire` 有效，并且 `SIZE=1`，或已越过预取阶段且 `emit_col_idx=0`。`u_column` 是按列生成的同步存储实例；`u_select` 是块边长为二的幂时的旋转选择实例，其他边长采用数组索引选择。
