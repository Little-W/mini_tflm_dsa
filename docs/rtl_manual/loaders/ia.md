# 输入激活加载器

![输入激活加载器实例连接](../figures/loaders/ia-instances.png)

可编辑图源：[ia-instances.drawio](../figures/loaders/ia-instances.drawio) · [SVG](../figures/loaders/ia-instances.svg)。控制器输出的启动及槽范围经顶层寄存后送入缓存管理器，槽范围同时结合基址与槽掩码计算。

### 功能与组成

`ia_loader` 根据矩阵尺寸和复用分组生成输入块请求，管理槽位、已完成块的标签与预取，并把完整输入行提供给计算阵列。`u_ctrl` 是 `ia_loader_ctrl`，负责遍历与请求调度；`u_cache_mgr` 是 `ia_loader_cache_mgr`，负责 DMA 返回数据的排列、外部存储端口和连续读出。存储阵列位于加载器外部。`ORDERED_JOB` 使能时，`ia_ordered_coordinate` 参与有序任务的坐标比较。

在 `npu_matrix_engine.u_ia_loader` 中，`ORDERED_JOB`、`p_register_dma_request` 和 `p_dma_source_layout` 均设为 1；是否启用共享写入级由上层参数决定。帧模式提供坐标基址、槽位基址及保留和预取控制。

### 主要接口

各信号的方向、位宽和作用见 [ia_loader 完整端口表](ia-ports.md#ia_loader)。

### 行为与时序

1. 空闲时 `init_cfg` 接收主要配置，内部计算分块和尾部参数。`cfg_compact` 只有在编译支持、`DATA_WIDTH=16` 且偏移位于 −127 至 128 时生效；紧凑格式使用字节存储并在读出时恢复偏移。
2. 控制器存在待装载工作时维持 `load_ia_req`，请求被授予且目标槽可用时登记请求。当前实例的外部请求经过寄存，授予只有与已登记请求同时有效才生效。缓存标签命中可以完成需求，未命中则通过 `ext_dma_start` 发起读取。完整传输结束后才更新可复用标签。
3. `send_ia_trigger && ia_data_valid` 接收整组发送请求。顶层将 `cache_l1_start` 及槽范围寄存一级后交给缓存管理器；管理器连续发送每个槽的有效行，`ia_row_valid` 与行数据及初始化、最终累加标志对应。`ia_tile_start` 在对应首个有效行之前两个周期出现。输出接口没有逐行 `ready`。
4. `cache_flush` 清除标签和预取上下文；运行中预取已发出时，配置切换须遵守 `prefetch_idle` 指示。预取启用还受保留缓存、维度、分组及容量条件限制。

#### 控制器装载请求时序

![输入装载请求时序](../figures/loaders/ia_request_timing.png)

[WaveJSON 源文件](../figures/loaders/ia_request_timing.json5) · [SVG](../figures/loaders/ia_request_timing.svg) · [离线交互页面](../figures/loaders/ia_request_timing.html)

此图对应 `ia_loader_ctrl` 内部接口。每格表示相邻上升沿之间的一个周期：示例在第 4 个刻度的上升沿接收 `load_issue = can_start_load && load_ia_req && load_ia_granted && !tl_start`，该边沿之后 `tl_start` 有效一个周期。图中授予等待时间仅为示例；内部请求仍可在后续工作完成之前保持有效。图中 `load_ia_granted` 是控制器输入，上层缓存命中和外部仲裁会影响该输入的产生。

### 组成模块

| 模块 | 输入与输出 | 行为及时序 |
|---|---|---|
| `ia_loader_ctrl` | 配置、`load_ia_granted`、`tl_tile_done`、`cache_tile_done`、`cache_l1_done`；输出 `tl_*`、`cache_l1_*`、`ia_data_valid` 和帧状态 | 遍历 L2、L1、权重及输入复用计数，管理槽有效和占用状态。`tl_start` 与描述符经寄存输出；预取和发送可重叠。 |
| `ia_loader_cache_mgr` | DMA `wr_*`、`l1_*`、槽行数、RAM 读数据；输出 RAM 命令、`ia_out` 及完成标记 | 排列通道与字节掩码，读出整行并保持数据与行有效、初始化和完成标志对应。支持紧凑格式时读出标志经过 3 级寄存，否则经过 2 级。 |
| `ia_buffer_wrapper` | `wr_en/wr_addr/wr_data/wr_mask`、`rd_en/rd_addr`；输出 `rd_data` | 独立同步读写包装器，读取为同步方式，复位清除读取有效状态并保留存储内容。本目录的 `ia_loader` 当前未实例化此模块。 |
| `ia_address_add` | `i_base`, `i_step` → `o_address` | 组合计算定宽模地址和。 |
| `ia_burst_decrement` | `i_beats` → `o_length` | 组合计算拍数减一并截取低 8 位。 |
| `ia_completion_select` | `i_events`, `i_ready` → `o_ready` | 按退休及完成事件选择预先形成的就绪结果。 |
| `ia_data_ready_select` | `i_eligible`, `i_clear_output`, `i_output_active`, `i_send_trigger`, `i_current_valid`, `i_output_done` → `o_data_valid` | 组合处理清除、启动、完成的优先顺序，产生发送许可。 |
| `ia_row_step_register` | `i_enable`, `i_tile_packed`, `i_use_16bits`, `i_reuse_num`, `i_row_stride`, `i_packed_tiles` → `o_tile_step`, `o_group_step` | 使能边沿保存块步长及组步长；支持 1、2、4、8、16、25、32、64 倍，其他数值按 1 倍处理。 |
| `ia_ordered_coordinate` | 当前和下一 `p/q` 基址、偏移、`i_update`、`i_p_target` → `o_p_match`, `o_update_match` | 分别比较当前 P 坐标及配置更新前后的 P、Q 分块位置；纯组合。 |
| `ia_ordered_coordinate_equal` | `i_a`, `i_b`, `i_target` → `o_equal` | 比较定宽坐标和去除低位后的高位。 |
| `ia_ordered_coordinate_same` | `i_base_a`, `i_base_b`, `i_offset` → `o_equal` | 检查两个基址加相同偏移后是否属于同一分块。 |
| `ia_ordered_coordinate_update` | `i_update`, `i_base`, `i_next_base`, `i_offset` → `o_equal` | 检查配置更新前后是否保持同一分块；未更新时结果有效。 |

### 输入加载器控制与缓存管理

下图展示控制器状态的主要转换。`S_LOAD` 的装载与发送可并行，`S_SEND` 中不满足转换条件时保持当前状态。具体时钟边界见前文时序说明。

![ia_loader_ctrl 状态转换](../figures/loaders/ia_ctrl-flow.png)

[ia_loader_ctrl 可编辑图源](../figures/loaders/ia_ctrl-flow.drawio) · [SVG](../figures/loaders/ia_ctrl-flow.svg)。`S_SEND` 返回 `S_LOAD` 的完整条件是 `cache_tile_done && !last_send && ia_iter_last && w_iter_last && !(prefetch_active && l1_load_complete)`；若该分组结束且下组预取已完成，控制器保持 `S_SEND`。

![输入缓存行读取条件](../figures/loaders/ia-cache-read-flow.png)

[行读取图源](../figures/loaders/ia-cache-read-flow.drawio) · [SVG](../figures/loaders/ia-cache-read-flow.svg)。`start_issue_now = l1_start && !l1_issue_active`；最后一行的判断为 `issue_row_idx_inc_now == issue_rows_now`。读地址与行有效、初始化和完成标志分别经过寄存，并在数据输出时对应；`tile_done` 与 `l1_done` 使用寄存后的行标志。
