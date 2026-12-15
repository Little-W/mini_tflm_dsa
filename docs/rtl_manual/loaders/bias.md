# 偏置加载器

![偏置加载器实例连接](../figures/loaders/bias-instances.png)

可编辑图源：[bias-instances.drawio](../figures/loaders/bias-instances.drawio)。控制器向缓冲器传递的装载启动信号 `load_start` 由 `ctrl_dma_start && (ctrl_dma_row_offset == 0)` 生成，装载完成信号 `load_done` 直接连接至 `ctrl_load_group_done`。

## 模块功能与接口说明

偏置加载器 `bias_loader` 由分组控制器 `u_ctrl`（模块名 `bias_loader_ctrl`）与双存储体缓冲器 `u_buffer`（模块名 `bias_loader_buffer`）组成。控制器负责按输出通道分组顺序调度外部偏置读取与存储体切换，缓冲器负责维护两个逻辑存储体的驻留范围与同步存储阵列，并按计算模式向写回流水线提供 32 位宽的向量偏置（权重驻留模式）或按行索引读取的标量偏置（输入驻留模式）。当前实例中单组最大缓存分块数由参数 `BIAS_GROUP_BLOCKS_MAX` 指定。

各端口的方向、位宽与详细定义见 [bias_loader 完整端口表](bias-ports.md#bias_loader)。

## 面积与控制逻辑瘦身设计

结合当前寄存器传输级源代码，`bias_loader`、`bias_loader_ctrl` 与 `bias_loader_buffer` 在端口精简、算术路径解耦以及块存储器时序保护方面实施了以下六项瘦身优化：

1. **输入驻留模式自主索引跟踪**：原位于上层 `npu_output_pipeline` 中的输入驻留模式（IS 模式）标量偏置行索引维护逻辑已下沉至 `bias_loader` 顶层，新增 `ia_row_valid` 与 `send_ia_trigger` 两个输入端口。顶层内部由 `group_read_start_int = is_mode && send_ia_trigger` 触发组首基址锁存，并维护窄位宽剩余行计数器 `is_bias_rem_to_last`（记录当前行距离末组基址的剩余行数），通过高位或归约与窄位宽比较替代全位宽加法与比较，减少跨模块布线与组合延迟。
2. **外部读 DMA 端口精简**：顶层移除了值恒定不变的冗余 DMA 配置端口，仅保留 `ext_dma_start`、`ext_dma_base_addr`、`ext_dma_rows_to_read`、`ext_dma_burst_len_m1`、`ext_dma_done`、`ext_dma_wr_row`、`ext_dma_wr_col_base`、`ext_dma_wr_data` 与 `ext_dma_wr_valid` 九组有效接口信号。
3. **十二态顺序控制与分状态独立加减法器**：`bias_loader_ctrl` 采用 12 态顺序编码状态机（`S_IDLE = 0`、`S_INIT_GEOM = 1`、`S_INIT_LAST = 2`、`S_INIT_MARK = 3`、`S_INIT_GROUP = 4`、`S_CMD = 5`、`S_REQ = 6`、`S_LOAD = 7`、`S_WAIT = 8`、`S_NEXT_IDX = 9`、`S_NEXT_MARK = 10` 与 `S_NEXT_GROUP = 11`）。控制器为不同状态分配独立的加减法器（`init_last_diff`、`cmd_base_addr_calc`、`req_tail_addr_calc`、`next_block_idx_calc`、`next_remaining_calc` 与 `next_group_end_step_calc`），打破多路选择器串联进位链的长路径；同时以窄位宽信号 `bounded_load_count_narrow`（位宽 `LOAD_CNT_W`）与独立寄存器 `prepared_group_end` 降低状态机多路选择深度，并提前输出下一时钟沿分组边界信号 `o_current_block_idx_nxt`、`o_group_blocks_needed_nxt` 与 `o_current_block_end_nxt`。
4. **共享同步存储与低扇出寄存驻留标志**：`bias_loader_buffer` 采用单个 64 位宽同步存储器 `u_storage`（`regfile`，按 8 位字节写使能 `p_write_unit = 8`，`p_no_change_collision = 1'b0`）供两个逻辑存储体共享。双存储体驻留命中标志 `resident_bank[1:0]` 在控制器预计算的次拍分组边界上提前求值并寄存（约束 `(* max_fanout = 64 *)`），据此直接生成 `load_block_valid = |resident_bank` 与 `load_block_bank = !resident_bank[0]`。
5. **窄位宽模减与二级幂移位寻址**：缓冲器内部使用位宽为 `BLOCK_ADDR_W` 的窄位宽模减计算 `current_block_offset`，并在 `READS_PER_BLOCK` 为 2 的幂次时直接采用位拼接与移位替代 32 位乘除法；权重驻留模式下直接复用 `ws_cache_block` 拼接得到 `ws_next_addr`，省去额外的 `ws_read_base_q` 地址寄存器。
6. **三路并行读写冲突检测与共享预译码写使能**：为了保护块存储器读使能端口 `ENARDEN` 的建立时间，缓冲器将标量起始读冲突 `rd_coll_scalar_start`、标量连续读冲突 `rd_coll_scalar_cont` 以及权重驻留读冲突 `rd_coll_ws` 拆分为三路并行比较，仅在最后一级查找表合并门控 `storage_i_rd_en = read_enable && !rd_collision`。向量缓存对 `ws_cache_pair` 共享预译码写使能信号（`ws_cache_en_base`、`ws_load_row0_en` 与 `ws_resp_en`），压缩写控制扇出。

## 工作行为与时序流程

外部发出 `init_cfg` 脉冲后，控制器在 `S_INIT_GEOM` 至 `S_INIT_GROUP` 四个状态内依次完成分块数量、末尾余块与首组边界的计算；当偏置基址 `bias_base` 或输出通道数 `m` 为零时，控制器不发起任何外部偏置装载请求。当目标偏置分组命中任一已驻留逻辑存储体时，控制器直接切换 `active_bank` 而不申请 DMA；若未命中，则持续拉高 `load_bias_req` 直至仲裁授予 `load_bias_granted` 有效，随后产生一个时钟周期的 `dma_start` 脉冲。当末尾偏置元素不足一个完整存储块时，控制器自动拆分尾块进行二次传输，并在末次 `dma_done` 返回时拉高 `load_group_done`。

缓冲器将 DMA 写入数据与完成标记寄存一级后再写入共享同步存储器并更新驻留范围。控制器仅在 `S_WAIT` 状态下检测 `bias_switch` 的上升沿以切换至下一偏置分组；在目标分组准备与切换期间，输出有效信号遵循 `bias_group_valid = bias_valid && !switch_pending`。在输入驻留模式下，`send_ia_trigger` 触发锁存当前分组基址与存储体编号，后续在每个 `ia_row_valid` 拍按内部递增的 `group_read_idx` 执行同步标量读取；在权重驻留模式下，输出等待对应的向量缓存 `ws_cache_pair` 就绪。任意模式下，若同步读地址与当拍写入地址重合，冲突检测逻辑都会自动抑制该拍的存储器读使能。

### 偏置装载请求时序

![偏置装载请求时序](../figures/loaders/bias_request_timing.png)

可编辑图源：[WaveJSON 源文件](../figures/loaders/bias_request_timing.json5) · [SVG](../figures/loaders/bias_request_timing.svg)。

该波形对应 `bias_loader_ctrl` 在驻留未命中且无尾块拆分时的装载握手过程。第 4 个刻度的时钟上升沿采样到 `load_bias_granted = 1` 之后，控制器输出 1 个时钟周期的高电平脉冲 `dma_start`；由于不存在待拆分的尾部短块，后续 `dma_done` 与 `load_group_done` 在同一时钟周期拉高。图中的仲裁等待周期与 DMA 传输周期仅为示例，实际拍数取决于总线仲裁结果与外部存储器响应延迟。

## 内部组成模块清单

顶层文件 `bias_loader.sv` 合并了 7 个纯组合辅助子模块（新增用于输入驻留模式标量索引推进的 `npu_output_bias_mask`、`npu_output_bias_row_select` 与 `npu_output_bias_advance`，移除了旧版未使用的 `bias_request_end_compare`）。各模块端口与功能如下表所示：

| 模块名称 | 主要输入与输出信号 | 功能行为与时序特征 |
| :--- | :--- | :--- |
| `bias_loader_ctrl` | 输入初始化配置、切换控制、`load_bias_granted`、`dma_done`、`load_block_valid/bank`；输出 DMA 描述符、次拍分组边界、`active_bank`、`switch_pending` | 执行 12 态顺序控制，管理双存储体驻留命中复用、尾块拆分读取与分组切换，并独立划分各状态算术加法器。 |
| `bias_loader_buffer` | 输入 `load_start/bank/block_idx/blocks_count`、DMA 字节写口、次拍分组边界与读模式；输出 `resident_bank`、`bias_valid`、向量与标量偏置 | 两个逻辑存储体共享单个 64 位同步 `regfile`，以三路并行地址比较保护同步读使能，并提供预译码控制的向量缓存。 |
| `bias_bank_readiness` | 输入 `i_bank_block`、`i_current_block`、`i_cache_block`、`i_resident`、`i_cache_valid`、`i_cache_bank`、`i_active_bank`、`i_is_mode`；输出 `o_cache_hit`、`o_bias_valid` | 组合逻辑检查驻留存储体与向量缓存是否满足当前工作模式的有效条件。 |
| `bias_read_enable_select` | 输入 `i_enable`、`i_write`、`i_scalar_next`、`i_scalar_collision`、`i_other_collision`；输出 `o_enable` | 当目标同步读地址与当前写地址冲突时抑制存储器读使能信号。 |
| `bias_resident_qualify` | 输入 `i_clear`、`i_loaded`、`i_below_start`、`i_above_end`；输出 `o_valid` | 组合逻辑判定已加载范围是否完整覆盖目标分组，清除信号具有最高优先级。 |
| `bias_scalar_word_match` | 输入 `i_base`、`i_index`、`i_word_address`；输出 `o_equal` | 比较定宽元素索引之和对应的 64 位存储字地址是否与写地址重合。 |
| `npu_output_bias_mask` | 输入有效通道与分组边界参数；输出有效掩码 | 组合生成输入驻留模式标量偏置读取时的有效行掩码。 |
| `npu_output_bias_row_select` | 输入当前剩余行计数与分组偏移；输出标量行选择索引 | 依据自主维护的剩余行计数选择当前有效行对应的偏置偏移。 |
| `npu_output_bias_advance` | 输入当前索引、推进使能与末组边界；输出下一拍索引状态 | 在 `ia_row_valid` 有效时推进输入驻留模式的标量偏置组内索引。 |

## 控制器状态转换与缓冲器驻留更新

![bias_loader_ctrl 状态转换](../figures/loaders/bias_ctrl-flow.png)

可编辑图源：[bias_ctrl-flow.drawio](../figures/loaders/bias_ctrl-flow.drawio) · [SVG](../figures/loaders/bias_ctrl-flow.svg)。控制器处于 `S_WAIT` 状态时，仅在检测到 `bias_switch_rise` 有效时才进入切换分支；若当前分组已为最后一组且 `bias_last_loop` 为高电平，则直接返回 `S_IDLE`。在运行过程中，外部拉高 `init_cfg` 同样可以触发控制器重新进入初始化状态。

![bias_loader_buffer 驻留状态更新](../figures/loaders/bias-buffer-resident-flow.png)

可编辑图源：[bias-buffer-resident-flow.drawio](../figures/loaders/bias-buffer-resident-flow.drawio) · [SVG](../figures/loaders/bias-buffer-resident-flow.svg)。图中 `load_done_q` 与 `load_bank_q` 分别为寄存一级后的装载完成信号与目标存储体编号；更新驻留状态时，`load_start` 的优先级高于 `load_done_q`。在偏置装载期间，权重驻留模式的向量缓存可直接旁路接收当前写入数据，随后读取其他已驻留分块时再由共享同步存储器的读返回数据刷新缓存。
