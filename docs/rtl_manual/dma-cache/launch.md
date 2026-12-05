# 填充候选和快照辅助模块

| 模块 | 功能与行为 |
|---|---|
| [`conv_cache_select_busy`](../../../rtl/npu/dma/cache/launch/conv_cache_select_busy.sv) | 提示查询占用时输出忙；工作请求处理时，需求候选检查同组冲突，预取候选还检查工作请求未命中。 |
| [`conv_cache_select_launch_ready`](../../../rtl/npu/dma/cache/launch/conv_cache_select_launch_ready.sv) | 根据填充容量、替换冲突、候选类型、查询就绪和提示占用，分别判断是否允许发送预取和需求请求。 |
| [`conv_cache_select_launch_merge`](../../../rtl/npu/dma/cache/launch/conv_cache_select_launch_merge.sv) | 将两路发送条件与工作请求处理、同组匹配及命中状态合并，判断是否允许开始填充。 |
| [`conv_cache_select_launch`](../../../rtl/npu/dma/cache/launch/conv_cache_select_launch.sv) | 实例化上述条件检查和合并模块，通过组合逻辑输出填充启动 `o_launch` 和预取填充启动 `o_prefetch_launch`。 |
| [`conv_cache_snapshot_valid`](../../../rtl/npu/dma/cache/launch/conv_cache_snapshot_valid.sv) | 根据当前有效位、标签及状态记录的占用、保持条件、启动和候选忙状态形成下一周期有效位；配置优先清零。 |
| [`conv_cache_snapshot_hold`](../../../rtl/npu/dma/cache/launch/conv_cache_snapshot_hold.sv) | 根据候选类型、查询状态、命中与替换冲突计算保持条件，并调用 `conv_cache_snapshot_valid` 形成下一周期有效位。 |

## 辅助模块端口清单

以下列出缓存辅助模块的端口。每行描述一个信号，方向相对于所列模块；`1` 表示单比特，参数化位宽及参数默认值沿用 RTL 声明。

### conv_cache_select_busy

默认参数：`p_prefetch=1'b1`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_hint_busy` | 输入 | 1 | 提示查询正在使用候选的标签及状态记录。 |
| `i_fire` | 输入 | 1 | 本周期消费工作请求。 |
| `i_set_match` | 输入 | 1 | 查询组号匹配。 |
| `i_hit` | 输入 | 1 | 当前请求命中。 |
| `o_busy` | 输出 | 1 | 提示占用或消费请求与候选冲突时置位；预取候选还受未命中条件限制。 |

### conv_cache_select_launch

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_capacity_ready` | 输入 | 1 | 填充容量与替换快照就绪。 |
| `i_victim_conflict` | 输入 | 1 | 当前需求占用待替换缓存路。 |
| `i_prefetch` | 输入 | 1 | 当前替换快照属于预取请求。 |
| `i_prefetch_ready` | 输入 | 1 | 预取地址及查询状态满足发送条件。 |
| `i_demand_ready` | 输入 | 1 | 需求地址及查询状态满足发送条件。 |
| `i_hint_busy` | 输入 | 1 | 提示查询正在使用替换组的标签及状态记录。 |
| `i_fire` | 输入 | 1 | 本周期消费工作请求。 |
| `i_set_match` | 输入 | 1 | 工作请求与替换快照使用同一组。 |
| `i_hit` | 输入 | 1 | 工作请求命中缓存。 |
| `o_launch` | 输出 | 1 | 当前替换请求可以开始填充。 |
| `o_prefetch_launch` | 输出 | 1 | 当前预取请求可以开始填充。 |

### conv_cache_select_launch_merge

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_prefetch_ready` | 输入 | 1 | 预先计算的结果，表示预取分支满足发送条件。 |
| `i_demand_ready` | 输入 | 1 | 预先计算的结果，表示需求分支满足发送条件。 |
| `i_fire` | 输入 | 1 | 本周期消费工作请求。 |
| `i_set_match` | 输入 | 1 | 工作请求使用当前替换组。 |
| `i_hit` | 输入 | 1 | 工作请求命中缓存。 |
| `o_launch` | 输出 | 1 | 至少一个分支满足发送条件且未被当前请求阻止时置位。 |

### conv_cache_select_launch_ready

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_capacity_ready` | 输入 | 1 | 填充容量与替换快照就绪。 |
| `i_victim_conflict` | 输入 | 1 | 当前需求占用待替换缓存路。 |
| `i_prefetch` | 输入 | 1 | 替换快照属于预取请求。 |
| `i_prefetch_ready` | 输入 | 1 | 预取地址及查询状态允许发送。 |
| `i_demand_ready` | 输入 | 1 | 需求地址及查询状态允许发送。 |
| `i_hint_busy` | 输入 | 1 | 提示查询正在使用当前组的标签及状态记录。 |
| `i_hit` | 输入 | 1 | 当前需求命中缓存。 |
| `o_prefetch_ready` | 输出 | 1 | 预取分支的预先计算条件均满足。 |
| `o_demand_ready` | 输出 | 1 | 需求分支的预先计算条件均满足。 |

### conv_cache_snapshot_hold

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_configure` | 输入 | 1 | 接收配置时清除快照有效位。 |
| `i_valid` | 输入 | 1 | 当前替换快照有效。 |
| `i_metadata_busy` | 输入 | 1 | 当前快照对应的标签或状态记录正在更新。 |
| `i_prefetch` | 输入 | 1 | 当前快照属于预取请求。 |
| `i_prefetch_snapshot` | 输入 | 1 | 预取地址与状态允许保留快照。 |
| `i_demand_snapshot` | 输入 | 1 | 需求地址与状态允许保留快照。 |
| `i_retire_eligible` | 输入 | 1 | 替换决策与填充资源允许结束快照。 |
| `i_prefetch_ready` | 输入 | 1 | 预取查询已经就绪。 |
| `i_demand_retire` | 输入 | 1 | 需求查询就绪且没有并发完成。 |
| `i_fire` | 输入 | 1 | 本周期接收工作请求。 |
| `i_hit` | 输入 | 1 | 当前查询命中缓存。 |
| `i_victim_conflict` | 输入 | 1 | 当前读取命中待替换缓存路。 |
| `i_launch` | 输入 | 1 | 本周期产生新的替换候选。 |
| `i_candidate_busy` | 输入 | 1 | 新候选的标签或状态记录正在更新。 |
| `o_next_valid` | 输出 | 1 | 下一周期的替换快照有效位。 |

### conv_cache_snapshot_valid

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_configure` | 输入 | 1 | 接收配置时清除有效位。 |
| `i_valid` | 输入 | 1 | 当前快照有效。 |
| `i_metadata_busy` | 输入 | 1 | 当前快照的标签或状态记录正在更新。 |
| `i_hold` | 输入 | 1 | 查询结果允许保持当前快照。 |
| `i_launch` | 输入 | 1 | 本周期产生新的替换候选。 |
| `i_candidate_busy` | 输入 | 1 | 新候选的标签或状态记录正在更新。 |
| `o_next_valid` | 输出 | 1 | 配置优先清除；否则根据当前快照或新候选计算下一周期有效位。 |

填充启动和等待的流程见[窗口缓存数据流](windowed-dataflow.md)。
