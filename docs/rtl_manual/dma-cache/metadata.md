# 元数据

## 单路元数据

[`conv_cache_metadata_way`](../../../rtl/npu/dma/cache/metadata/conv_cache_metadata_way.sv) 默认管理 32 个集合，需求队列深度为 4，行移位为 4，标签位宽为 `32-p_line_shift`，代次位宽为 `17-p_line_shift`，替换顺序为 32 位。模块分别保存有效位、标签、窗口代次和替换顺序，并向多个查询来源提供结果。配置清除逐组写入有效位 0；填充更新写入的有效值要求填充成功且未启用旁路。同拍写入可以转发至查询结果。配置尚未完成、清除期间和同组同路正在填充时，对应有效输出受到屏蔽。标签具有同步与异步读取路径，代次及替换顺序经同步候选读取。

![单路元数据的主要功能](../figures/dma-cache/metadata-way.png)

有效位转发模块用于单项需求队列的候选读取分支；[metadata-way.drawio](../figures/dma-cache/metadata-way.drawio) 保存可编辑图形。参数 `p_preview_request=0`、`p_set_width=$clog2(p_sets)`，其余参数及默认值见前文。以下未注明位宽的信号均为单比特。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 时钟上升沿更新元数据并同步读取标签和替换信息。 |
| `rst_n` | 输入 | 1 | 低电平禁止有效位写入并控制查询有效位保存。 |
| `i_cfg_accept` | 输入 | 1 | 指示本周期接收配置，期间保持保存的查询有效位。 |
| `i_configured` | 输入 | 1 | 指示配置完成，允许向外输出有效缓存行状态。 |
| `i_clearing` | 输入 | 1 | 指示清除有效位，选择清除组并屏蔽各读口有效结果。 |
| `i_bypass` | 输入 | 1 | 启用旁路时，填充更新不会将该组有效位置一。 |
| `i_windowed` | 输入 | 1 | 控制窗口模式下命中替换信息更新，并禁止普通提示更新。 |
| `i_metadata_enable` | 输入 | 1 | 允许清除、填充、命中及提示事件更新元数据。 |
| `i_metadata_fill` | 输入 | 1 | 表示填充元数据更新事件，选择本路时更新相应有效位。 |
| `i_metadata_fill_good` | 输入 | 1 | 指示填充完成且数据有效，用于写入标签、填充代次及替换顺序。 |
| `i_metadata_hit` | 输入 | 1 | 表示命中元数据更新事件，选择本路时更新命中代次及相关顺序。 |
| `i_fill_active` | 输入 | 1 | 填充进行中时屏蔽本路对应填充组的有效读取结果。 |
| `i_fill_selected` | 输入 | 1 | 指示本路承担填充，限定有效位、标签和填充元数据更新。 |
| `i_hit_selected` | 输入 | 1 | 指示本路被命中选择，限定命中代次及替换信息更新。 |
| `i_clear_set` | 输入 | `p_set_width` | 指定清除有效位及替换来源记录的组号。 |
| `i_fill_set` | 输入 | `p_set_width` | 指定填充元数据写入组，并用于屏蔽同组查询。 |
| `i_lookup_set` | 输入 | `p_set_width` | 指定命中代次和命中替换顺序的写入组。 |
| `i_candidate_set` | 输入 | `p_set_width` | 指定替换选择所需代次及顺序信息的同步读取组。 |
| `i_read_set` | 输入 | `6 × p_set_width` | 提供六个有效位读口的组号；其中部分组号也用于标签及提示元数据读取。 |
| `i_offer_tag_set` | 输入 | `2 × p_set_width` | 指定当前及下一预取候选的同步标签读取组。 |
| `i_lookup_snapshot_set` | 输入 | `p_set_width` | 提供保存的查询组号，用于查询有效结果与填充组比较。 |
| `i_lookup_candidate_set` | 输入 | `4 × p_set_width` | 提供队首、下一项、输入及缺失请求的候选组号，用于查询有效位及候选标签读取。 |
| `i_lookup_input_set` | 输入 | `2 × p_set_width` | 分别提供正式输入和预读输入组号，用于独立读取和写入转发。 |
| `i_lookup_candidate_select` | 输入 | 2 | 选择四个查询候选中的有效位并在查询边沿保存。 |
| `i_lookup_preview_selected` | 输入 | 1 | 在输入候选被选中时选择预读输入的有效位。 |
| `i_lookup_saved_fill_match` | 输入 | 1 | 单项队列配置下提供保存查询组与填充组的匹配结果，供有效位屏蔽使用。 |
| `i_fill_tag` | 输入 | `32-p_line_shift` | 提供成功填充后写入本路填充组的标签。 |
| `i_hint_tag` | 输入 | `32-p_line_shift` | 与提示读口标签比较，匹配时允许更新提示替换顺序。 |
| `i_fill_epoch` | 输入 | `p_epoch_width` | 提供成功填充时写入填充组的窗口代次。 |
| `i_hit_epoch` | 输入 | `p_epoch_width` | 提供选中本路命中时写入查询组的窗口代次。 |
| `i_fill_rank` | 输入 | 32 | 提供成功填充时保存的替换顺序。 |
| `i_hit_rank` | 输入 | 32 | 提供命中更新时保存的替换顺序。 |
| `i_hint_rank` | 输入 | 32 | 提供提示查询匹配时保存的替换顺序。 |
| `i_hint_resolved` | 输入 | 1 | 指示提示查询完成，与有效位和标签匹配共同触发提示顺序更新。 |
| `i_hint_valid` | 输入 | 1 | 指示下一次使用提示有效，参与命中替换顺序更新资格判断。 |
| `i_select_stage_valid` | 输入 | 1 | 替换选择阶段有效时暂停候选代次及顺序信息读取。 |
| `i_lookup_unknown` | 输入 | 1 | 仅在未定义 `SYNTHESIS` 时存在；指示查询控制或地址含未知位，选择四态读取处理。 |
| `i_tag_read_valid` | 输入 | 5 | 仅在定义 `NPU_SIM_ASSERT` 时存在；逐口指示标签读取结果被消费，供仿真断言检查。 |
| `i_select_metadata_busy` | 输入 | 1 | 仅在定义 `NPU_SIM_ASSERT` 时存在；指示候选元数据正在更新，控制仿真断言检查时机。 |
| `o_valid` | 输出 | 6 | 输出六个读取位置的有效状态，并屏蔽清除期间及本路正在填充的组。 |
| `o_tags` | 输出 | `5 × (32-p_line_shift)` | 输出五个同步标签读口的标签，分别对应查询、另一读取口、两个预取候选及提示。 |
| `o_lookup_tag_raw` | 输出 | `32-p_line_shift` | 输出当前查询组的异步标签，用于即时比较。 |
| `o_request_tag_raw` | 输出 | `32-p_line_shift` | 多项队列且启用预读时输出正式输入组的异步标签，其他配置输出零。 |
| `o_request_valid_raw` | 输出 | 1 | 多项队列且启用预读时输出正式输入组经同周期写入转发的有效位，其他配置输出零。 |
| `o_lookup_valid_raw` | 输出 | 1 | 输出当前查询组有效位，并转发同周期对该组的有效位写入。 |
| `o_lookup_valid_saved` | 输出 | 1 | 输出在查询边沿保存的有效位。 |
| `o_lookup_source_tags` | 输出 | `4 × (32-p_line_shift)` | 单项队列时输出队首、正式输入、缺失请求及可选预读来源的异步标签；未使用的来源输出零。 |
| `o_lookup_source_valid` | 输出 | 4 | 单项队列时输出对应候选来源经同周期写入转发的有效位；未使用的来源输出零。 |
| `o_epoch` | 输出 | `p_epoch_width` | 根据候选组保存的来源记录选择命中代次或填充代次。 |
| `o_rank` | 输出 | 32 | 根据候选组保存的来源记录选择命中、提示或填充替换顺序。 |

同步标签在上升沿采样，代次、顺序及来源在 `!i_select_stage_valid` 时更新读取结果，选择阶段有效时保持。填充成功且选中本路时写入标签、填充代次和顺序；选中本路的命中更新命中代次，窗口模式或提示有效时更新命中顺序。非窗口模式下，提示已解析、提示读口有效且标签相同时写入提示顺序。来源编码为 2 时选命中代次与顺序，为 1 时选提示顺序和填充代次，其他值选择填充代次与顺序。

| 辅助模块 | 接口及行为 |
|---|---|
| [`conv_cache_rank_table`](../../../rtl/npu/dma/cache/metadata/conv_cache_rank_table.sv) | 默认深度 128，利用三组 2 位异或存储编码替换顺序的来源；清除优先，同地址更新按填充、提示、命中顺序选择。`read_en` 在上升沿保存读取结果，未使能时保持。 |
| [`conv_cache_rank_hit_write`](../../../rtl/npu/dma/cache/metadata/conv_cache_rank_hit_write.sv) | 输出 `clear || (eligible && hit)`。 |
| [`conv_cache_metadata_rank_hit`](../../../rtl/npu/dma/cache/metadata/conv_cache_metadata_rank_hit.sv) | 更新使能、命中、选中本路均有效，且窗口模式或提示有效时输出写入资格。 |
| [`conv_cache_valid_forward`](../../../rtl/npu/dma/cache/metadata/conv_cache_valid_forward.sv) | 同地址清除优先输出 0，其次转发填充值，否则输出存储值。 |
| [`conv_cache_metadata_eligibility`](../../../rtl/npu/dma/cache/metadata/conv_cache_metadata_eligibility.sv) | 对 `p_conditions` 个条件进行与归约，默认宽度为 5。 |
| [`conv_cache_metadata_hit_select`](../../../rtl/npu/dma/cache/metadata/conv_cache_metadata_hit_select.sv) | 工作请求与需求请求分别选择编号最高的命中路，并与对应资格及旁路资格合并；默认 `p_ways=2`。 |
| [`conv_cache_metadata_hit_finish`](../../../rtl/npu/dma/cache/metadata/conv_cache_metadata_hit_finish.sv) | 旁路资格、工作请求选中资格或需求请求选中资格中任一成立时输出完成资格。 |
| [`conv_cache_victim_qualification`](../../../rtl/npu/dma/cache/metadata/conv_cache_victim_qualification.sv) | 查询就绪且旁路资格成立，或需求资格与任一选中命中成立时输出资格。 |
| [`conv_cache_lookup_valid_select`](../../../rtl/npu/dma/cache/metadata/conv_cache_lookup_valid_select.sv) | 根据缺失状态、队列占用、消费事件、输入有效状态及预读选择，在队首、正式输入、缺失和预读有效位之间选择。 |
| [`conv_cache_lookup_set_match`](../../../rtl/npu/dma/cache/metadata/lookup/conv_cache_lookup_set_match.sv) | 默认集合宽度 4；旁路优先选择填充组，其他情况下根据缺失状态选择需求组或工作组，再与替换快照组比较。 |

## 辅助模块端口清单

### 元数据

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
| `i_eligible` | 输入 | 1 | 命中写入具备资格。 |
| `i_hit` | 输入 | 1 | 当前发生命中。 |
| `o_write` | 输出 | 1 | 清除或具备资格的命中时使能写入。 |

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
| `i_conditions` | 输入 | `p_conditions` | 并行形成的资格条件。 |
| `o_eligible` | 输出 | 1 | 所有资格条件均成立时置位。 |

#### conv_cache_metadata_hit_select

默认参数：`p_ways=2`，`p_selected_way=0`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_work_eligible` | 输入 | 1 | 工作请求具备元数据更新资格。 |
| `i_demand_eligible` | 输入 | 1 | 缺失请求具备元数据更新资格。 |
| `i_bypass_eligible` | 输入 | 1 | 旁路填充具备元数据更新资格。 |
| `i_work_hits` | 输入 | `p_ways` | 工作请求的各路命中位。 |
| `i_demand_hits` | 输入 | `p_ways` | 缺失请求的各路命中位。 |
| `o_hit` | 输出 | 1 | 旁路具备资格，或具备资格的请求选择当前路时置位；较高路号优先。 |

#### conv_cache_metadata_hit_finish

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_bypass_eligible` | 输入 | 1 | 旁路填充具备元数据更新资格。 |
| `i_work_eligible` | 输入 | 1 | 工作请求具备元数据更新资格。 |
| `i_demand_eligible` | 输入 | 1 | 缺失请求具备元数据更新资格。 |
| `i_work_selected` | 输入 | 1 | 工作请求选中当前缓存路。 |
| `i_demand_selected` | 输入 | 1 | 缺失请求选中当前缓存路。 |
| `o_hit` | 输出 | 1 | 旁路具备资格或具备资格的请求选中当前路时置位。 |

#### conv_cache_victim_qualification

默认参数：`p_ways=2`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_lookup_ready` | 输入 | 1 | 需求查询完成。 |
| `i_demand_eligible` | 输入 | 1 | 需求请求具备元数据更新资格。 |
| `i_bypass_eligible` | 输入 | 1 | 旁路填充具备元数据更新资格。 |
| `i_selected_hits` | 输入 | `p_ways` | 各路命中且选为替换路的指示位。 |
| `o_conflict` | 输出 | 1 | 查询就绪且旁路具备资格，或需求具备资格并命中替换路时置位。 |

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

## 辅助模块结构图

### 替换来源存储

![替换来源存储结构](../figures/dma-cache/helper-conv_cache_rank_table.png)

可编辑图源：[helper-conv_cache_rank_table.drawio](../figures/dma-cache/helper-conv_cache_rank_table.drawio)。

### 元数据命中选择

![元数据命中选择结构](../figures/dma-cache/helper-conv_cache_metadata_hit_select.png)

可编辑图源：[helper-conv_cache_metadata_hit_select.drawio](../figures/dma-cache/helper-conv_cache_metadata_hit_select.drawio)。
