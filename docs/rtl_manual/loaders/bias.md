# 偏置加载器

![偏置加载器实例连接](../figures/loaders/bias-instances.png)

可编辑图源：[bias-instances.drawio](../figures/loaders/bias-instances.drawio) · [SVG](../figures/loaders/bias-instances.svg)。图中控制器向缓冲器传递的 `load_start` 为 `ctrl_dma_start && (ctrl_dma_row_offset == 0)`，`load_done` 连接 `ctrl_load_group_done`。

### 功能与接口

`bias_loader` 由 `u_ctrl` 的 `bias_loader_ctrl` 调度偏置分组，由 `u_buffer` 的 `bias_loader_buffer` 管理两个驻留范围和同步存储，提供向量或按索引读取的标量。当前实例的偏置数据宽度为 32 位，组大小由 `BIAS_GROUP_BLOCKS_MAX` 指定。

各信号的方向、位宽和作用见 [bias_loader 完整端口表](bias-ports.md#bias_loader)。

### 行为与时序

`init_cfg` 后控制器计算分块和分组；`bias_base` 或 `m` 为零时不请求偏置装载。已驻留范围命中时切换存储体，否则维持 `load_bias_req` 直至授予，随后产生一个周期的 `dma_start`。不足完整块的末尾数据在需要时单独传输，末次 `dma_done` 形成 `load_group_done`。缓冲器将 DMA 输入和完成标记寄存一级后写入及登记驻留状态。`bias_switch` 仅在等待状态检测上升沿；目标分组准备期间 `bias_group_valid = bias_valid && !switch_pending`。标量读取使用同步存储，`group_read_start` 保存基址与存储体，后续使用 `group_read_idx`。向量模式则会等待对应的向量缓存就绪；此外，当相同地址正在写入时，系统会抑制同步读取。

#### 偏置装载请求时序

![偏置装载请求时序](../figures/loaders/bias_request_timing.png)

[WaveJSON 源文件](../figures/loaders/bias_request_timing.json5) · [SVG](../figures/loaders/bias_request_timing.svg) · [离线交互页面](../figures/loaders/bias_request_timing.html)

此图对应 `bias_loader_ctrl`，以请求未命中且没有尾块拆分为例。第 4 个刻度的上升沿采样授予后，`dma_start` 保持有效一个周期；`dma_done` 与 `load_group_done` 在无待处理尾块时同周期有效。图中的授予等待时间和 DMA 执行时间仅为示例，实际长度由仲裁及 DMA 返回决定。

### 组成模块

| 模块 | 输入与输出 | 行为及时序 |
|---|---|---|
| `bias_loader_ctrl` | 初始化及分组控制、`load_bias_granted`, `dma_done`, `load_block_valid/bank`；输出 DMA 描述符、范围、`active_bank`, `switch_pending` | 依序准备分组、请求、加载和切换；支持双存储体驻留复用和尾块拆分。 |
| `bias_loader_buffer` | `load_start/bank/block_idx/blocks_count`, DMA 字节数据、当前块和读取模式；输出驻留命中、`bias_valid`, 向量和标量 | 两个逻辑存储体共用按字节写入、同步读取的存储器；加载完成后登记范围，提供向量缓存。 |
| `bias_bank_readiness` | `i_bank_block`, `i_current_block`, `i_cache_block`, `i_resident`, `i_cache_valid`, `i_cache_bank`, `i_active_bank`, `i_is_mode` → `o_cache_hit`, `o_bias_valid` | 组合检查驻留范围和向量缓存是否满足当前模式。 |
| `bias_read_enable_select` | `i_enable`, `i_write`, `i_scalar_next`, `i_scalar_collision`, `i_other_collision` → `o_enable` | 当相同地址正在写入时，阻止所选同步读取。 |
| `bias_request_end_compare` | `i_base`, `i_count`, `i_end` → `o_outside` | 以扩展位宽比较请求末端与驻留范围末端；当前 `bias_loader_buffer` 已改用共享 `shared_request_end` 比较及 `parallel_prefix_add` 四态参考路径，未直接实例化该模块。 |
| `bias_resident_qualify` | `i_clear`, `i_loaded`, `i_below_start`, `i_above_end` → `o_valid` | 通过组合逻辑判断驻留数据是否有效，清除优先。 |
| `bias_scalar_word_match` | `i_base`, `i_index`, `i_word_address` → `o_equal` | 比较定宽元素索引之和所在的存储字地址。 |

### 偏置加载器控制与缓冲结构

![bias_loader_ctrl 状态转换](../figures/loaders/bias_ctrl-flow.png)

[bias_loader_ctrl 可编辑图源](../figures/loaders/bias_ctrl-flow.drawio) · [SVG](../figures/loaders/bias_ctrl-flow.svg)。`S_WAIT` 中只有检测到 `bias_switch_rise` 才能切换；如果当前为最后一组且 `bias_last_loop` 有效，则返回空闲。当 `SIZE` 为二的幂且计数位宽满足条件时，初始化计算使用 `u_rounded`，其余参数使用 RTL 中的通用计算分支。`init_cfg` 在运行时也可重新初始化控制器。

![bias_loader_buffer 驻留状态更新](../figures/loaders/bias-buffer-resident-flow.png)

[bias_loader_buffer 可编辑图源](../figures/loaders/bias-buffer-resident-flow.drawio) · [SVG](../figures/loaders/bias-buffer-resident-flow.svg)。`load_done_q` 和 `load_bank_q` 为寄存后的完成信号与存储体编号；`load_start` 优先于 `load_done_q` 更新驻留状态。加载期间向量缓存也可以直接接收写入数据，随后读取驻留块时可由同步存储返回数据更新。
