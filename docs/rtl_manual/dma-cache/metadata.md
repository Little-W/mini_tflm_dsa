# 缓存标签与状态

## 单路标签与状态

[`conv_cache_metadata_way`](../../../rtl/npu/dma/cache/metadata/conv_cache_metadata_way.sv) 默认管理 32 个集合，需求队列深度为 4，行移位为 4，标签位宽为 `32-p_line_shift`，通道分段编号位宽为 `17-p_line_shift`，替换顺序为 32 位。模块分别保存有效位、标签、通道分段编号和替换顺序，并向多个查询来源提供结果。配置清除逐组写入有效位 0；填充更新写入的有效值要求填充成功且未启用旁路。同一周期写入的有效位可以直接传递至查询结果。配置尚未完成、清除期间和同组同路正在填充时，对应有效输出受到屏蔽。标签具有同步与异步读取路径，通道分段编号及替换顺序经同步候选读取。

窗口模式的 `rank` 保存建议保留截止的输出行号，作为缓存替换的参考；`epoch` 保存通道分段编号，输出行按结果图从上到下自 0 编号。启用行号计算时，短像素模式会额外保留一个输出行，并将结果限制到 `output_h-1`。填充成功时写入对应的 `fill_retire`，后续命中时直接写入本请求解码后的 `retire`。数据被覆盖后如再次需要，可从外部重新读取。非窗口模式下，顺序可来自下一次使用位置的预测。输入行、输出行与通道分段等概念及示例见[窗口缓存复用原理](../design/window-cache-reuse.md)。

![单路标签与状态的主要功能](../figures/dma-cache/metadata-way.png)

有效位转发模块用于单项需求队列的候选读取分支；[metadata-way.drawio](../figures/dma-cache/metadata-way.drawio) 保存可编辑图形。参数 `p_preview_request=0`、`p_set_width=$clog2(p_sets)`，其余参数及默认值见前文。以下未注明位宽的信号均为单比特。

图中 `u_fill_epoch` 与 `u_fill_rank` 的写入使能为 `fill_update`，`u_hit_epoch` 的写入使能为 `hit_update`，`u_hit_rank` 的写入使能为 `rank_hit_update`，`u_hint_rank` 的写入使能为 `hint_update`。`conv_cache_rank_table` 保存清除、填充、提示和命中的来源。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 时钟上升沿更新缓存记录，并同步读取标签和替换信息。 |
| `rst_n` | 输入 | 1 | 低电平禁止有效位写入并控制查询有效位保存。 |
| `i_cfg_accept` | 输入 | 1 | 指示本周期接收配置，期间保持保存的查询有效位。 |
| `i_configured` | 输入 | 1 | 指示配置完成，允许向外输出有效缓存行状态。 |
| `i_clearing` | 输入 | 1 | 指示清除有效位，选择清除组并屏蔽各读口有效结果。 |
| `i_bypass` | 输入 | 1 | 启用旁路时，填充更新不会将该组有效位置一。 |
| `i_windowed` | 输入 | 1 | 控制窗口模式下命中替换信息更新，并禁止普通提示更新。 |
| `i_metadata_enable` | 输入 | 1 | 允许清除、填充、命中及提示事件更新标签和状态记录。 |
| `i_metadata_fill` | 输入 | 1 | 表示填充记录更新事件，选择本路时更新相应有效位。 |
| `i_metadata_fill_good` | 输入 | 1 | 指示填充完成且数据有效，用于写入标签、通道分段编号及替换顺序。 |
| `i_metadata_hit` | 输入 | 1 | 表示命中记录更新事件，选择本路时更新命中的通道分段编号及相关顺序。 |
| `i_fill_active` | 输入 | 1 | 填充进行中时屏蔽本路对应填充组的有效读取结果。 |
| `i_fill_selected` | 输入 | 1 | 指示本路承担填充，允许更新该路的有效位、标签和填充记录。 |
| `i_hit_selected` | 输入 | 1 | 指示本路被命中选择，限定通道分段编号及替换信息更新。 |
| `i_clear_set` | 输入 | `p_set_width` | 指定清除有效位及替换来源记录的组号。 |
| `i_fill_set` | 输入 | `p_set_width` | 指定填充记录的写入组，并用于屏蔽同组查询。 |
| `i_lookup_set` | 输入 | `p_set_width` | 指定命中的通道分段编号和替换顺序的写入组。 |
| `i_candidate_set` | 输入 | `p_set_width` | 指定替换选择所需通道分段编号及顺序信息的同步读取组。 |
| `i_read_set` | 输入 | `6 × p_set_width` | 提供六个有效位读口的组号；其中部分组号也用于读取标签及提示记录。 |
| `i_offer_tag_set` | 输入 | `2 × p_set_width` | 指定当前及下一预取候选的同步标签读取组。 |
| `i_lookup_snapshot_set` | 输入 | `p_set_width` | 提供保存的查询组号，用于查询有效结果与填充组比较。 |
| `i_lookup_candidate_set` | 输入 | `4 × p_set_width` | 提供队首、下一项、输入及缺失请求的候选组号，用于查询有效位及候选标签读取。 |
| `i_lookup_input_set` | 输入 | `2 × p_set_width` | 分别提供正式输入和预读输入组号，用于独立读取和写入转发。 |
| `i_lookup_candidate_select` | 输入 | 2 | 选择四个查询候选中的有效位并在查询边沿保存。 |
| `i_lookup_preview_selected` | 输入 | 1 | 在输入候选被选中时选择预读输入的有效位。 |
| `i_lookup_saved_fill_match` | 输入 | 1 | 单项队列配置下提供保存查询组与填充组的匹配结果，供有效位屏蔽使用。 |
| `i_fill_tag` | 输入 | `32-p_line_shift` | 提供成功填充后写入本路填充组的标签。 |
| `i_hint_tag` | 输入 | `32-p_line_shift` | 与提示读口标签比较，匹配时允许更新提示替换顺序。 |
| `i_fill_epoch` | 输入 | `p_epoch_width` | 提供成功填充时写入填充组的通道分段编号。 |
| `i_hit_epoch` | 输入 | `p_epoch_width` | 提供选中本路命中时写入查询组的通道分段编号。 |
| `i_fill_rank` | 输入 | 32 | 提供填充成功时保存的顺序；窗口模式下为 `fill_retire`。 |
| `i_hit_rank` | 输入 | 32 | 提供命中时写入的顺序；窗口模式下为当前请求解码后的 `retire`。 |
| `i_hint_rank` | 输入 | 32 | 提供提示查询匹配时保存的替换顺序。 |
| `i_hint_resolved` | 输入 | 1 | 指示提示查询完成，与有效位和标签匹配共同触发提示顺序更新。 |
| `i_hint_valid` | 输入 | 1 | 指示下一次使用提示有效，用于判断是否允许更新命中的替换顺序。 |
| `i_select_stage_valid` | 输入 | 1 | 替换选择阶段有效时暂停候选通道分段编号及顺序信息读取。 |
| `i_lookup_unknown` | 输入 | 1 | 仅在未定义 `SYNTHESIS` 时存在；指示查询控制或地址含未知位，选择四态读取处理。 |
| `i_tag_read_valid` | 输入 | 5 | 仅在定义 `NPU_SIM_ASSERT` 时存在；逐口指示标签读取结果被消费，供仿真断言检查。 |
| `i_select_metadata_busy` | 输入 | 1 | 仅在定义 `NPU_SIM_ASSERT` 时存在；指示候选标签或状态记录正在更新，控制仿真断言检查时机。 |
| `o_valid` | 输出 | 6 | 输出六个读取位置的有效状态，并屏蔽清除期间及本路正在填充的组。 |
| `o_tags` | 输出 | `5 × (32-p_line_shift)` | 输出五个同步标签读口的标签，分别对应查询、另一读取口、两个预取候选及提示。 |
| `o_lookup_tag_raw` | 输出 | `32-p_line_shift` | 输出当前查询组的异步标签，用于即时比较。 |
| `o_request_tag_raw` | 输出 | `32-p_line_shift` | 多项队列且启用预读时输出正式输入组的异步标签，其他配置输出零。 |
| `o_request_valid_raw` | 输出 | 1 | 多项队列且启用预读时输出正式输入组经同周期写入转发的有效位，其他配置输出零。 |
| `o_lookup_valid_raw` | 输出 | 1 | 输出当前查询组有效位，并转发同周期对该组的有效位写入。 |
| `o_lookup_valid_saved` | 输出 | 1 | 输出在查询边沿保存的有效位。 |
| `o_lookup_source_tags` | 输出 | `4 × (32-p_line_shift)` | 单项队列时输出队首、正式输入、缺失请求及可选预读来源的异步标签；未使用的来源输出零。 |
| `o_lookup_source_valid` | 输出 | 4 | 单项队列时输出对应候选来源经同周期写入转发的有效位；未使用的来源输出零。 |
| `o_epoch` | 输出 | `p_epoch_width` | 根据候选组保存的来源记录选择命中或填充时保存的通道分段编号。 |
| `o_rank` | 输出 | 32 | 根据候选组保存的来源记录选择命中、提示或填充替换顺序。 |

同步标签在上升沿采样，通道分段编号、顺序及来源在 `!i_select_stage_valid` 时更新读取结果，选择阶段有效时保持。填充成功且选中本路时写入标签、通道分段编号和填充顺序；命中本路时更新命中通道分段编号，窗口模式或提示有效时更新命中顺序。窗口模式下，命中顺序直接使用本请求的解码结果。非窗口模式下，提示已解析、提示读口有效且标签相同时写入提示顺序。来源编码为 2 时选择命中编号与顺序，为 1 时选择提示顺序和填充编号，其他值选择填充编号与顺序。

| 辅助模块 | 接口及行为 |
|---|---|
| [`conv_cache_rank_table`](../../../rtl/npu/dma/cache/metadata/conv_cache_rank_table.sv) | 默认深度 128，利用三组 2 位异或存储编码替换顺序的来源；清除优先，同地址更新按填充、提示、命中顺序选择。`read_en` 在上升沿保存读取结果，未使能时保持。 |
| [`conv_cache_rank_hit_write`](../../../rtl/npu/dma/cache/metadata/conv_cache_rank_hit_write.sv) | 输出 `clear || (eligible && hit)`。 |
| [`conv_cache_metadata_rank_hit`](../../../rtl/npu/dma/cache/metadata/conv_cache_metadata_rank_hit.sv) | 更新使能、命中、选中本路均有效，且窗口模式或提示有效时，允许写入。 |
| [`conv_cache_valid_forward`](../../../rtl/npu/dma/cache/metadata/conv_cache_valid_forward.sv) | 同地址清除优先输出 0，其次转发填充值，否则输出存储值。 |
| [`conv_cache_metadata_eligibility`](../../../rtl/npu/dma/cache/metadata/conv_cache_metadata_eligibility.sv) | 对 `p_conditions` 个条件取逻辑与，默认条件数为 5。 |
| [`conv_cache_metadata_hit_select`](../../../rtl/npu/dma/cache/metadata/conv_cache_metadata_hit_select.sv) | 工作请求与需求请求分别选择编号最高的命中路，并合并相应请求和旁路的处理条件；默认 `p_ways=2`。 |
| [`conv_cache_metadata_hit_finish`](../../../rtl/npu/dma/cache/metadata/conv_cache_metadata_hit_finish.sv) | 允许处理旁路、工作请求选中当前路或需求请求选中当前路，任一条件成立时输出完成标志。 |
| [`conv_cache_victim_qualification`](../../../rtl/npu/dma/cache/metadata/conv_cache_victim_qualification.sv) | 查询就绪且允许处理旁路，或需求请求满足处理条件且命中选中的替换路时，输出有效标志。 |
| [`conv_cache_lookup_valid_select`](../../../rtl/npu/dma/cache/metadata/conv_cache_lookup_valid_select.sv) | 根据缺失状态、队列占用、消费事件、输入有效状态及预读选择，在队首、正式输入、缺失和预读有效位之间选择。 |
| [`conv_cache_lookup_set_match`](../../../rtl/npu/dma/cache/metadata/lookup/conv_cache_lookup_set_match.sv) | 默认集合宽度 4；旁路优先选择填充组，其他情况下根据缺失状态选择需求组或工作组，再与替换快照组比较。 |

## 辅助模块端口清单

### 标签与状态更新

位宽中的参数采用模块声明的参数；参数的默认值列于相应模块标题下。

#### conv_cache_metadata_rank_hit

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_enable` | 输入 | 1 | 允许当前更新。 |
| `i_hit` | 输入 | 1 | 当前请求命中。 |
| `i_selected` | 输入 | 1 | 当前缓存路被选中。 |
| `i_windowed` | 输入 | 1 | 使用窗口索引。 |
| `i_hint_valid` | 输入 | 1 | 下一次使用提示有效。 |
| `o_update` | 输出 | 1 | 允许更新且命中、选中，并且采用窗口索引或提示有效时置位。 |

#### conv_cache_rank_table

默认参数：`p_depth=128`，`p_addr_width=$clog2(p_depth)`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟，上升沿更新读取结果。 |
| `i_clear_en` | 输入 | 1 | 清除指定组的替换来源，优先于写入。 |
| `i_clear_addr` | 输入 | `p_addr_width` | 清除的组地址。 |
| `i_write_en` | 输入 | 1 | 允许事件写入替换来源。 |
| `i_fill_valid` | 输入 | 1 | 填充事件有效。 |
| `i_hint_valid` | 输入 | 1 | 下一次使用提示事件有效。 |
| `i_hit_valid` | 输入 | 1 | 命中事件有效。 |
| `i_fill_addr` | 输入 | `p_addr_width` | 填充事件的组地址。 |
| `i_hint_addr` | 输入 | `p_addr_width` | 提示事件的组地址。 |
| `i_hit_addr` | 输入 | `p_addr_width` | 命中事件的组地址。 |
| `i_read_en` | 输入 | 1 | 允许更新同步读出结果。 |
| `i_read_addr` | 输入 | `p_addr_width` | 待读取的组地址。 |
| `o_read_data` | 输出 | 2 | 同步读出的替换来源编号；读使能无效时保持。 |

同地址事件按填充、提示、命中的顺序选择写入。

#### conv_cache_rank_hit_write

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_clear` | 输入 | 1 | 清除来源存储。 |
| `i_eligible` | 输入 | 1 | 命中请求满足写入条件。 |
| `i_hit` | 输入 | 1 | 当前发生命中。 |
| `o_write` | 输出 | 1 | 执行清除，或命中请求满足写入条件时，使能写入。 |

#### conv_cache_valid_forward

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_clear_write` | 输入 | 1 | 本周期写入清除有效位。 |
| `i_clear_match` | 输入 | 1 | 读取组与清除组相同。 |
| `i_fill_write` | 输入 | 1 | 本周期写入填充有效位。 |
| `i_fill_match` | 输入 | 1 | 读取组与填充组相同。 |
| `i_fill_valid` | 输入 | 1 | 填充写入的有效位。 |
| `i_stored_valid` | 输入 | 1 | 存储器读出的有效位。 |
| `o_valid` | 输出 | 1 | 转发后的有效位，清除优先于填充，否则采用存储值。 |

#### conv_cache_metadata_eligibility

默认参数：`p_conditions=5`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_conditions` | 输入 | `p_conditions` | 并行计算的各项检查结果。 |
| `o_eligible` | 输出 | 1 | 所有检查条件均成立时置位。 |

#### conv_cache_metadata_hit_select

默认参数：`p_ways=2`，`p_selected_way=0`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_work_eligible` | 输入 | 1 | 工作请求满足更新标签和状态的条件。 |
| `i_demand_eligible` | 输入 | 1 | 缺失请求满足更新标签和状态的条件。 |
| `i_bypass_eligible` | 输入 | 1 | 旁路填充满足更新标签和状态的条件。 |
| `i_work_hits` | 输入 | `p_ways` | 工作请求的各路命中位。 |
| `i_demand_hits` | 输入 | `p_ways` | 缺失请求的各路命中位。 |
| `o_hit` | 输出 | 1 | 旁路满足更新条件，或满足更新条件的请求选择当前路时置位；较高路号优先。 |

#### conv_cache_metadata_hit_finish

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_bypass_eligible` | 输入 | 1 | 旁路填充满足更新标签和状态的条件。 |
| `i_work_eligible` | 输入 | 1 | 工作请求满足更新标签和状态的条件。 |
| `i_demand_eligible` | 输入 | 1 | 缺失请求满足更新标签和状态的条件。 |
| `i_work_selected` | 输入 | 1 | 工作请求选中当前缓存路。 |
| `i_demand_selected` | 输入 | 1 | 缺失请求选中当前缓存路。 |
| `o_hit` | 输出 | 1 | 旁路满足更新条件，或满足更新条件的请求选中当前路时置位。 |

#### conv_cache_victim_qualification

默认参数：`p_ways=2`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_lookup_ready` | 输入 | 1 | 需求查询完成。 |
| `i_demand_eligible` | 输入 | 1 | 需求请求满足更新标签和状态的条件。 |
| `i_bypass_eligible` | 输入 | 1 | 旁路填充满足更新标签和状态的条件。 |
| `i_selected_hits` | 输入 | `p_ways` | 各路命中且选为替换路的指示位。 |
| `o_conflict` | 输出 | 1 | 查询就绪且旁路满足更新条件，或需求请求满足更新条件并命中替换路时置位。 |

#### conv_cache_lookup_valid_select

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `rst_n` | 输入 | 1 | 复位电平，参与未知状态处理。 |
| `i_cfg_accept` | 输入 | 1 | 当前周期接收新配置，参与未知状态处理。 |
| `i_foreground_state` | 输入 | 2 | 前台状态，编码 1 表示缺失处理。 |
| `i_request_occupied` | 输入 | 1 | 单项请求队列已占用。 |
| `i_request_fire` | 输入 | 1 | 当前工作请求被处理。 |
| `i_input_valid` | 输入 | 1 | 正式输入或预读输入可供读取。 |
| `i_preview_selected` | 输入 | 1 | 选择预读请求作为输入来源。 |
| `i_source_valid` | 输入 | 4 | 分别给出队首、正式输入、缺失请求和预读的有效位，位序依次为 0 至 3。 |
| `i_address_valid` | 输入 | 1 | 控制含未知值时按完整地址计算的参考有效位。 |
| `i_saved_valid` | 输入 | 1 | 复位或配置控制含未知值时使用的已保存结果。 |
| `o_valid` | 输出 | 1 | 当前查询需要保存的有效位。 |

#### conv_cache_lookup_set_match

默认参数：`p_set_width=4`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_bypass` | 输入 | 1 | 当前请求使用已完成的需求填充旁路。 |
| `i_miss` | 输入 | 1 | 前台正在处理需求缺失。 |
| `i_fill_set` | 输入 | `p_set_width` | 旁路填充的组号。 |
| `i_demand_set` | 输入 | `p_set_width` | 已保存需求请求的组号。 |
| `i_work_set` | 输入 | `p_set_width` | 当前工作请求的组号。 |
| `i_select_set` | 输入 | `p_set_width` | 替换选择快照的组号。 |
| `o_match` | 输出 | 1 | 所选查询组号与替换选择快照组号相同。 |

替换优先顺序及其例子见[窗口缓存数据流](windowed-dataflow.md)。
