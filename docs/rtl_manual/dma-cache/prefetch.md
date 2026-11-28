# 预取辅助模块

| 模块 | 功能与行为 |
|---|---|
| [`conv_cache_next_line`](../../../rtl/npu/dma/cache/prefetch/conv_cache_next_line.sv) | 对 32 位地址加 `2**p_line_shift`，保留低位字节偏移并输出最高位进位，默认 `p_line_shift=7`。 |
| [`conv_cache_increment_bit`](../../../rtl/npu/dma/cache/prefetch/conv_cache_increment_bit.sv) | 输出当前位与所有低位的与归约值的异或，默认低位输入宽度为 1。 |
| [`conv_cache_offer_duplicate`](../../../rtl/npu/dma/cache/prefetch/conv_cache_offer_duplicate.sv) | 默认标签宽度 25、条目数 10。分别检查当前与下一片段是否匹配在途填充标签或有效缓存及预取条目；当前片段重复且下一片段有效时选择下一片段，并报告所选片段是否重复。 |
| [`conv_cache_offer_match_select`](../../../rtl/npu/dma/cache/prefetch/conv_cache_offer_match_select.sv) | 根据捕获状态、当前匹配和复位期间的候选匹配选择结果；`p_capture_matches` 控制捕获状态与匹配结果的关系。 |
| [`conv_cache_prefetch_check_ready`](../../../rtl/npu/dma/cache/prefetch/conv_cache_prefetch_check_ready.sv) | 预取待处理且查询就绪，并且没有同组填充占用时输出就绪。 |
| [`conv_cache_prefetch_check`](../../../rtl/npu/dma/cache/prefetch/conv_cache_prefetch_check.sv) | 在检查就绪条件基础上排除同组启动；配置期间输出 0。 |
| [`conv_cache_prefetch_epoch_value`](../../../rtl/npu/dma/cache/prefetch/conv_cache_prefetch_epoch_value.sv) | 推入时根据工作请求处理事件选择两个待入队代次比较结果，否则选择队列条目的比较结果。 |
| [`conv_cache_prefetch_priority`](../../../rtl/npu/dma/cache/prefetch/conv_cache_prefetch_priority.sv) | 默认深度 8，从队首开始循环选择第一个匹配位置并输出独热结果；没有匹配时选择队首。 |

## 辅助模块端口清单

以下列出缓存辅助模块的端口。每行描述一个信号，方向相对于所列模块；`1` 表示单比特，参数化位宽及参数默认值沿用 RTL 声明。

### conv_cache_next_line

默认参数：`p_line_shift=7`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_address` | 输入 | 32 | 输入字节地址。 |
| `o_address` | 输出 | 32 | 地址增加 `2**p_line_shift` 后的低 32 位。 |
| `o_carry` | 输出 | 1 | 地址递增产生的最高位进位。 |

### conv_cache_increment_bit

默认参数：`p_lower_width=1`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_bit` | 输入 | 1 | 当前地址位。 |
| `i_lower` | 输入 | `p_lower_width` | 当前位以下与进位有关的各位。 |
| `o_bit` | 输出 | 1 | 下方各位全为 1 时翻转的当前地址位。 |

### conv_cache_offer_duplicate

默认参数：`p_tag_width=25`，`p_entries=10`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_fill_active` | 输入 | 1 | 存在尚未完成的填充。 |
| `i_fill_tag` | 输入 | `p_tag_width` | 在途填充的缓存行标签。 |
| `i_offer_tag` | 输入 | `2*p_tag_width` | 当前片段和下一片段各自的标签。 |
| `i_valid` | 输入 | `2*p_entries` | 两个片段各自参与比较的条目有效位。 |
| `i_tag` | 输入 | `2*p_entries*p_tag_width` | 两个片段各自比较的缓存及预取队列条目标签。 |
| `i_next_fragment` | 输入 | 1 | 下一片段有效。 |
| `o_choose_next` | 输出 | 1 | 当前片段重复且下一片段有效时选择下一片段。 |
| `o_duplicate` | 输出 | 1 | 选中片段已驻留或正在填充。 |

### conv_cache_offer_match_select

默认参数：`p_capture_matches=1'b1`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `rst_n` | 输入 | 1 | 低有效复位。 |
| `i_capture` | 输入 | 1 | 本周期保存候选字段。 |
| `i_current_match` | 输入 | 1 | 当前字段的地址匹配结果。 |
| `i_reset_captured_match` | 输入 | 1 | 复位期间新字段的匹配结果。 |
| `i_reset_held_match` | 输入 | 1 | 复位期间已保存字段的匹配结果。 |
| `o_match` | 输出 | 1 | 正常时为捕获条件匹配参数或当前匹配的结果；复位时根据捕获信号选择对应结果。 |

### conv_cache_prefetch_check

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_configure` | 输入 | 1 | 接收配置时清除检查结果。 |
| `i_pending` | 输入 | 1 | 存在已保存的有效活动预取项。 |
| `i_lookup_ready` | 输入 | 1 | 预取标签与组号快照就绪。 |
| `i_fill_busy` | 输入 | 1 | 本周期更新填充元数据。 |
| `i_fill_set_match` | 输入 | 1 | 填充元数据与预取查询使用同一组。 |
| `i_launch` | 输入 | 1 | 本周期开始替换填充。 |
| `i_launch_set_match` | 输入 | 1 | 替换填充与预取查询使用同一组。 |
| `o_next_checked` | 输出 | 1 | 下一周期可使用保存的预取命中结果。 |

### conv_cache_prefetch_check_ready

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_pending` | 输入 | 1 | 存在有效活动预取项。 |
| `i_lookup_ready` | 输入 | 1 | 预取标签与组号快照就绪。 |
| `i_fill_busy` | 输入 | 1 | 本周期更新填充元数据。 |
| `i_fill_set_match` | 输入 | 1 | 填充更新与预取查询使用同一组。 |
| `o_eligible` | 输出 | 1 | 活动预取与快照就绪且无同组填充更新时置位。 |

### conv_cache_prefetch_epoch_value

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_push` | 输入 | 1 | 本周期压入预取候选。 |
| `i_fire` | 输入 | 1 | 本周期消费工作请求。 |
| `i_offer_work` | 输入 | 1 | 预取候选与工作请求代次相同。 |
| `i_offer_demand` | 输入 | 1 | 预取候选与缺失请求代次相同。 |
| `i_slot_work` | 输入 | 1 | 当前槽位与工作请求代次相同。 |
| `o_value` | 输出 | 1 | 压入时根据工作请求是否消费选择候选代次比较值，否则保留槽位比较值。 |

### conv_cache_prefetch_priority

默认参数：`p_depth=8`，`p_address_width=(p_depth <= 1 ? 1 : $clog2(p_depth))`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_match` | 输入 | `p_depth` | 各队列位置的代次匹配位。 |
| `i_head` | 输入 | `p_address_width` | 循环队列的起始位置。 |
| `o_select` | 输出 | `p_depth` | 从队首起按循环次序选择的首个匹配位置；无匹配时选择队首。 |

## 辅助模块结构图

### 下一缓存行地址

![下一缓存行地址计算](../figures/dma-cache/helper-conv_cache_next_line.png)

可编辑图源：[helper-conv_cache_next_line.drawio](../figures/dma-cache/helper-conv_cache_next_line.drawio)。

### 预取重复检查

![预取重复检查结构](../figures/dma-cache/helper-conv_cache_offer_duplicate.png)

可编辑图源：[helper-conv_cache_offer_duplicate.drawio](../figures/dma-cache/helper-conv_cache_offer_duplicate.drawio)。

### 预取查询检查

![预取查询检查结构](../figures/dma-cache/helper-conv_cache_prefetch_check.png)

可编辑图源：[helper-conv_cache_prefetch_check.drawio](../figures/dma-cache/helper-conv_cache_prefetch_check.drawio)。
