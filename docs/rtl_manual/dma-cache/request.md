# 正式请求处理

## `conv_cache_request_path`

源码：[conv_cache_request_path.sv](../../../rtl/npu/dma/cache/request/conv_cache_request_path.sv)。默认 `p_sets=32`、`p_ways=2`、`p_line_bytes=16`、`p_bus_width=32`、`p_read_width=32`、`p_demand_depth=4`。请求描述宽度为 `131+p_set_width`，包括四个 32 位字段 `address`、`epoch`、`retire`、`progress`，集合号，以及 `geometry`、`event_first`、`in_range` 三个单比特。请求与响应队列由父模块保存，本模块形成队列进出事件、查询快照和响应选择。

![请求处理的主要功能](../figures/dma-cache/request-path.png)

图表示主要处理关系；`conv_cache_snapshot_fields` 用于单项需求队列分支。[request-path.drawio](../figures/dma-cache/request-path.drawio) 保存可编辑图形。

除前述容量参数外，`p_set_width=$clog2(p_sets)`、`p_line_shift=$clog2(p_line_bytes)`、`p_word_width=$clog2(p_line_bytes/4)`、`p_way_width=(p_ways==1 ? 1 : $clog2(p_ways))`；`p_defer_retire_shift` 和 `p_preview_request` 默认为 0。以下记 `Q_A` 为 `p_demand_depth<=1 ? 1 : $clog2(p_demand_depth)`，`Q_C` 为 `$clog2(p_demand_depth+1)`，`W_A` 为 `$clog2(p_sets*(p_line_bytes/4))`，`R_W` 为 `131+p_set_width`。除注明位宽以外均为单比特。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 时钟上升沿保存查询快照及相关状态。 |
| `rst_n` | 输入 | 1 | 低电平复位查询有效位及其他控制状态。 |
| `i_cfg_valid` | 输入 | 1 | 配置请求有效时阻止接收正式请求，并参与配置接收判断。 |
| `i_cfg_ready` | 输入 | 1 | 与配置有效信号共同表示配置被接收，用于清除快照有效状态。 |
| `i_req_valid` | 输入 | 1 | 表示正式读取请求有效，与接收就绪信号形成接收事件。 |
| `o_req_ready` | 输出 | 1 | 根据配置、队列容量及响应消费情况表示可接收正式请求。 |
| `i_preview_valid` | 输入 | 1 | 表示预读输入有效，用于保存预读来源资格。 |
| `i_preview_addr` | 输入 | 32 | 提供预读字节地址，用于生成预读组号及地址范围判断。 |
| `i_preview_index_valid` | 输入 | 1 | 在窗口模式下指示预读窗口索引可用于计算组号。 |
| `i_preview_index` | 输入 | 32 | 提供预读窗口索引，其低位可作为预读组号。 |
| `i_req_addr` | 输入 | 32 | 提供正式请求字节地址，用于构造请求描述及缓存查询。 |
| `i_req_geometry` | 输入 | 1 | 标记正式请求采用几何布局，随请求描述保存。 |
| `i_req_event_first` | 输入 | 1 | 标记正式请求为几何事件首拍，随请求描述保存。 |
| `o_rsp_valid` | 输出 | 1 | 表示按请求顺序输出的响应数据及错误状态有效。 |
| `i_rsp_ready` | 输入 | 1 | 表示下游可接收响应，与响应有效信号形成消费事件。 |
| `o_rsp_data` | 输出 | `p_read_width` | 输出命中读取数据或已保存响应数据，错误响应数据由处理路径清零。 |
| `o_rsp_error` | 输出 | 1 | 指示当前有效响应的错误状态。 |
| `o_rsp_success` | 输出 | 1 | 表示当前有成功响应可供下游接收。 |
| `o_rsp_failure` | 输出 | 1 | 表示当前有错误响应可供下游接收。 |
| `i_req_window_index_valid` | 输入 | 1 | 在窗口模式下指示正式请求窗口索引可用于计算组号。 |
| `i_req_window_index` | 输入 | 32 | 提供正式请求窗口索引，其低位可作为请求组号。 |
| `i_req_window_epoch` | 输入 | 32 | 随正式请求保存窗口代次，供后续元数据处理使用。 |
| `i_req_window_retire` | 输入 | 32 | 随正式请求保存释放顺序或待解码的释放字段。 |
| `i_req_window_progress` | 输入 | 32 | 随正式请求保存窗口进度。 |
| `i_fg_state` | 输入 | 2 | 提供前台状态，控制工作请求、缺失查询及普通响应的选择。 |
| `i_fill_state` | 输入 | 2 | 提供填充状态，用于屏蔽正在填充的缓存路及跟踪填充活动。 |
| `i_configured` | 输入 | 1 | 指示缓存已配置，参与请求接收与处理资格判断。 |
| `i_clearing` | 输入 | 1 | 指示正在清除元数据，期间禁止接收及处理请求。 |
| `i_clear_set` | 输入 | `p_set_width` | 提供当前清除组号，单项队列配置下用于识别清除完成。 |
| `i_base_q` | 输入 | 32 | 提供已配置输入区域起始字节地址，用于预读范围比较。 |
| `i_end_q` | 输入 | 32 | 提供已配置输入区域结束地址，预读地址须小于此值。 |
| `i_bypass_q` | 输入 | 1 | 启用缓存旁路，改变查询准备、命中及填充路选择。 |
| `i_windowed_q` | 输入 | 1 | 启用窗口索引组号，并参与在途请求接收限制。 |
| `i_lookup_tag` | 输入 | `p_ways × (32-p_line_shift)` | 各路同步读取标签，与保存的工作地址和缺失地址分别比较。 |
| `i_valid_lookup` | 输入 | `p_ways` | 各路查询有效位，在多项队列配置下限定标签命中。 |
| `i_request_tag_raw` | 输入 | `p_ways × (32-p_line_shift)` | 各路正式输入组的异步标签，用于提前形成正式请求命中。 |
| `i_request_valid_raw` | 输入 | `p_ways` | 各路正式输入组经过同周期写入转发的有效位，限定提前命中。 |
| `i_demand_addr` | 输入 | 32 | 提供当前缺失请求字节地址，用于缺失查询及字地址比较。 |
| `i_demand_set` | 输入 | `p_set_width` | 提供当前缺失请求组号，用于缺失查询和快照匹配。 |
| `i_response_error` | 输入 | 1 | 提供普通处理响应的错误状态，出错时处理结果数据清零。 |
| `i_demand_filled` | 输入 | 1 | 指示当前缺失请求已填充，参与旁路查询命中判断。 |
| `i_demand_fill_set` | 输入 | `p_set_width` | 提供旁路填充组号，用于旁路查询及快照匹配。 |
| `i_demand_fill_way` | 输入 | `p_way_width` | 提供旁路填充路号，旁路模式下作为查询选择路。 |
| `o_lookup_addr` | 输出 | 32 | 输出当前工作查询地址；缺失处理时选择缺失地址。 |
| `o_lookup_set` | 输出 | `p_set_width` | 输出工作、缺失或旁路填充组号，供当前查询使用。 |
| `o_lookup_candidate_set` | 输出 | `4 × p_set_width` | 按索引 0 至 3 输出队首、下一项、输入和缺失请求组号。 |
| `o_lookup_input_set` | 输出 | `2 × p_set_width` | 索引 0 输出正式输入组号，索引 1 输出预读输入组号。 |
| `o_lookup_hit` | 输出 | 1 | 表示当前查询或已保存的提前读取结果命中。 |
| `o_work_tag_hits` | 输出 | `p_ways` | 逐路给出保存的工作请求地址与有效标签的匹配结果。 |
| `o_demand_tag_hits` | 输出 | `p_ways` | 逐路给出缺失请求地址与有效标签的匹配结果。 |
| `o_lookup_way` | 输出 | `p_way_width` | 输出命中路号；旁路时选择填充路，提前读取有效时选择保存的路。 |
| `o_req_fire` | 输出 | 1 | 表示工作请求具备容量与查询条件并开始处理。 |
| `o_lookup_range` | 输出 | 1 | 输出当前工作或缺失查询的地址范围判断。 |
| `o_work_range` | 输出 | 1 | 输出保存的工作请求地址范围判断。 |
| `i_demand_range` | 输入 | 1 | 提供当前缺失请求是否位于输入区域的判断。 |
| `i_offer_retire_q` | 输入 | 32 | 提供已保存预取描述的释放字段，供释放顺序解码。 |
| `i_fill_set` | 输入 | `p_set_width` | 提供当前填充组号，用于查询冲突与快照有效性判断。 |
| `i_fill_way` | 输入 | `p_way_width` | 提供当前填充路号，用于屏蔽正在填充的路。 |
| `i_select_launch` | 输入 | 1 | 指示替换选择发出新填充，用于更新填充活动状态。 |
| `i_range_below` | 输入 | 12 | 提供地址范围比较结果；本模块使用位 0、1 判断正式地址是否在配置区域内。 |
| `i_ram_wen` | 输入 | 1 | 指示当前周期写入缓存数据，用于检测读取与填充写入冲突。 |
| `o_spec_read_conflict` | 输出 | 1 | 指示当前查询读取与填充数据写入访问同一存储分组。 |
| `i_ram_rdata` | 输入 | `p_read_width` | 提供已保存的普通读取数据，作为非快速命中响应数据。 |
| `i_span_rsp_valid` | 输入 | 1 | 填充传输响应有效，与就绪和末拍共同结束填充活动。 |
| `i_span_rsp_ready` | 输入 | 1 | 填充传输响应可接收，与有效和末拍共同结束填充活动。 |
| `i_span_last` | 输入 | 1 | 标记填充传输最后一拍，用于更新填充活动状态。 |
| `i_span_addr` | 输入 | 32 | 提供当前填充传输字节地址，用于判断数据读取冲突。 |
| `i_request_queue` | 输入 | `p_demand_depth` 项，每项 `p_request_width` | 提供按接收顺序保存的请求描述数组，供队首及下一项查询选择。 |
| `o_incoming_request` | 输出 | `p_request_width` | 输出由正式输入地址、窗口元数据、组号和范围标志组成的请求描述。 |
| `o_work_request` | 输出 | `p_request_width` | 输出在查询边沿保存的工作请求描述。 |
| `o_processing_request` | 输出 | `p_request_width` | 输出处理请求描述；预读直接处理时补充正式输入的窗口及几何元数据。 |
| `o_lookup_input_valid` | 输出 | 1 | 表示正式输入有效或预读功能已启用，可选择输入作为查询候选。 |
| `o_preview_active` | 输出 | 1 | 指示正式请求可使用先前准备且匹配的预读结果。 |
| `o_preview_source_select` | 输出 | 1 | 指示当前输入查询选择预读地址而非正式输入地址。 |
| `o_retire_decode_output` | 输出 | `2 × 32` | 索引 0 输出工作请求释放顺序，索引 1 输出预取释放顺序；可按参数执行移位解码。 |
| `o_lookup_read_set` | 输出 | `p_set_width` | 输出当前同步存储读取选用的组号。 |
| `o_lookup_snapshot_set` | 输出 | `p_set_width` | 输出在查询边沿保存的读取组号。 |
| `o_lookup_read_word` | 输出 | 30 | 输出当前存储读取字地址，即所选字节地址的位 `[31:2]`。 |
| `o_lookup_snapshot_valid` | 输出 | 1 | 指示已保存快照通过数据写入及元数据填充冲突检查。 |
| `o_lookup_ready` | 输出 | 1 | 根据前台状态输出工作请求或缺失请求的快照准备状态。 |
| `o_work_lookup_ready` | 输出 | 1 | 表示工作请求具有可用且匹配的查询快照。 |
| `o_demand_lookup_ready` | 输出 | 1 | 表示缺失请求的字地址及相应组号与有效快照匹配。 |
| `o_demand_word_matches_q` | 输出 | 1 | 输出在查询边沿保存的缺失请求字地址匹配结果。 |
| `i_saved_response_data` | 输入 | `p_read_width` | 提供响应队列队首数据，供顺序输出。 |
| `i_saved_response_error` | 输入 | 1 | 提供响应队列队首错误状态。 |
| `i_request_head` | 输入 | `p_queue_addr_width` | 选择请求队列队首及其下一项。 |
| `i_request_count` | 输入 | `p_queue_count_width` | 提供请求队列占用数量，控制工作请求及读取来源选择。 |
| `i_response_count` | 输入 | `p_queue_count_width` | 提供响应队列占用数量，控制响应容量及输出选择。 |
| `i_outstanding_count` | 输入 | `p_queue_count_width` | 提供已接收但尚未返回的请求数量，用于限制请求接收。 |
| `o_accepted_request` | 输出 | 1 | 正式请求有效且就绪时表示请求已接收。 |
| `o_consumed_response` | 输出 | 1 | 响应有效且下游就绪时表示响应已被消费。 |
| `o_request_push` | 输出 | 1 | 表示已接收的正式请求需要写入请求队列。 |
| `o_request_pop` | 输出 | 1 | 表示请求队列非空且队首请求已开始处理。 |
| `o_response_push` | 输出 | 1 | 表示当前处理响应需要保存到响应队列。 |
| `o_response_pop` | 输出 | 1 | 表示响应队列非空且下游就绪，队首响应被取出。 |
| `o_core_rsp_ready` | 输出 | 1 | 表示响应队列有空位或可同时取出队首，能够保存处理结果。 |
| `o_core_rsp_error` | 输出 | 1 | 输出当前处理结果的错误状态；快速命中时为零。 |
| `o_fast_hit_response` | 输出 | 1 | 表示普通快速命中或已保存的提前读取结果可形成响应。 |
| `i_bypass_launch` | 输入 | 1 | 指示旁路请求发出新填充，用于更新填充活动状态。 |
| `o_core_rsp_data` | 输出 | `p_read_width` | 输出当前处理结果数据，选择命中数据或普通读取数据。 |
| `i_speculative_data` | 输入 | `p_ways` 项，每项 `p_read_width` | 提供各路同步读取数据，按命中路或已保存路选择响应。 |
| `i_speculative_address` | 输入 | `p_way_addr_width` | 提供当前推测读取的存储地址，用于未知控制状态下的冲突计算。 |
| `i_fill_word_address` | 输入 | `p_way_addr_width` | 提供填充写入的存储字地址，用于读取与写入冲突判断。 |
| `i_metadata_enable` | 输入 | 1 | 允许元数据更新，与成功填充共同参与快照冲突判断。 |
| `i_metadata_fill_good` | 输入 | 1 | 指示当前填充成功，与元数据更新使能共同使同组查询快照无效。 |
| `o_lookup_candidate_select` | 输出 | 2 | 输出当前查询候选编号：0 队首、1 下一项、2 输入、3 缺失请求。 |
| `i_lookup_valid_next` | 输入 | `p_ways` | 提供各路下一查询的有效位，单项队列配置下在查询边沿保存。 |
| `o_lookup_saved_fill_set_match` | 输出 | 1 | 单项队列配置下指示保存的查询组与填充组相同；其他配置为零。 |

模块为正式请求、预读以及缺失请求准备集合号和标签比较，并根据队列占用选择工作项。有效查询快照与组号、字地址一起限定命中结果；同组填充元数据写入及数据存储冲突参与快照有效性判断。有效位在低有效复位或配置接收时清除，其余周期按查询结果更新。对于多项队列，满足条件的同步读取结果可以直接响应，受阻时进入响应队列。数据选择时较高编号的命中路优先，旁路填充可使用填充路；具体路径受 `p_demand_depth`、`p_preview_request` 和 `p_defer_retire_shift` 影响。

`o_accepted_request=i_req_valid && o_req_ready`，`o_consumed_response=o_rsp_valid && i_rsp_ready`。当深度大于 1 时，接收资格要求已配置、未清除、没有配置请求，并且未完成数量小于深度或同周期消费响应；非窗口模式还要求没有其他未完成请求或同周期释放名额。`o_request_push` 排除同周期经预读直接处理的请求，`o_request_pop` 仅在队列非空且工作请求被处理时有效。响应队列保存受阻的结果；请求地址、数据和有效资格经同一读取边沿准备，因数据写入冲突或同组元数据更新而无效的查询在后续周期重新准备。

多项队列分支中，`o_rsp_success` 和 `o_rsp_failure` 分别由响应队列与已保存的同步读取有效状态形成；这两个状态均不以 `i_rsp_ready` 限定。队首错误响应与有效同步读取结果同时存在时，两者的组合表达式可以同时为 1。

## 请求查询辅助模块

以下模块为组合逻辑，参数宽度沿用各模块声明；路径相对于 `rtl/npu/dma/cache/request`。

| 模块 | 功能与行为 |
|---|---|
| [`conv_cache_demand_lookup`](../../../rtl/npu/dma/cache/request/lookup/conv_cache_demand_lookup.sv) | 快照有效、字地址匹配，并按旁路状态选择需求组匹配或填充组匹配时，输出需求查询就绪。 |
| [`conv_cache_work_lookup`](../../../rtl/npu/dma/cache/request/lookup/conv_cache_work_lookup.sv) | 快照有效时，普通路径要求快照匹配；旁路路径要求组号及字地址匹配。 |
| [`conv_cache_input_set_match`](../../../rtl/npu/dma/cache/request/lookup/conv_cache_input_set_match.sv) | 地址与索引为 32 位；按索引有效状态选择索引低位或相邻地址段异或的集合号，与填充组比较。默认 `p_set_width=4`、`p_line_shift=7`。 |
| [`conv_cache_preview_set_match`](../../../rtl/npu/dma/cache/request/lookup/conv_cache_preview_set_match.sv) | 窗口模式且索引有效时比较索引集合，否则比较地址异或集合；默认参数与输入集合比较模块相同。 |
| [`conv_cache_tag_qualification`](../../../rtl/npu/dma/cache/request/lookup/conv_cache_tag_qualification.sv) | 缓存运行、有效位和标签匹配均成立，且不存在同组同路填充冲突时输出命中资格。 |
| [`conv_cache_lookup_qualifier`](../../../rtl/npu/dma/cache/request/lookup/conv_cache_lookup_qualifier.sv) | 默认 `p_ways=2`。缺失模式选择旁路填充完成或需求命中归约；非旁路且非缺失时归约工作请求命中。 |
| [`conv_cache_lookup_hit`](../../../rtl/npu/dma/cache/request/lookup/conv_cache_lookup_hit.sv) | 将工作和需求命中资格分别与对应查询就绪条件合并。 |
| [`conv_cache_demand_hit`](../../../rtl/npu/dma/cache/request/lookup/conv_cache_demand_hit.sv) | 缺失且查询就绪时，由旁路填充完成或普通路径任一路命中形成需求命中。 |
| [`conv_cache_lookup_qualification`](../../../rtl/npu/dma/cache/request/lookup/conv_cache_lookup_qualification.sv) | 结合已保存读取来源的冲突和有效状态、预读同组同字的数据写冲突以及同组元数据写入，形成查询资格。 |

![查询命中资格的内部结构](../figures/dma-cache/helper-conv_cache_lookup_hit.png)

可编辑图源为 [helper-conv_cache_lookup_hit.drawio](../figures/dma-cache/helper-conv_cache_lookup_hit.drawio)。

## 队列和释放序号辅助模块

| 模块 | 功能与行为 |
|---|---|
| [`conv_cache_queued_read_select`](../../../rtl/npu/dma/cache/request/queue/conv_cache_queued_read_select.sv) | 在缺失、队首、下一项和输入候选之间选择 2 位结果，选择条件包括队列是否为空、是否消费、是否存在多项以及输入是否有效。 |
| [`conv_cache_queued_preview`](../../../rtl/npu/dma/cache/request/queue/conv_cache_queued_preview.sv) | 比较前拍预读选择、队列空闲、前台状态、32 位地址与集合号；保存的范围位需为确定值。 |
| [`conv_cache_request_qualification`](../../../rtl/npu/dma/cache/request/queue/conv_cache_request_qualification.sv) | 存在待处理项，且旁路有效或查询快照有效并匹配时，输出处理事件。 |
| [`conv_cache_retire_decode`](../../../rtl/npu/dma/cache/request/queue/conv_cache_retire_decode.sv) | 根据 32 位描述字段中的 `[17:0]` 和 `[21:18]` 计算右移结果；位 22 为 1 时输出 `32'hffff_ffff`，分别计算输入与保存值后选择来源。 |
| [`conv_cache_retire_shift`](../../../rtl/npu/dma/cache/request/queue/conv_cache_retire_shift.sv) | 对 18 位输入按 2 位选择值右移 0、`p_step`、`2*p_step` 或 `3*p_step`，默认 `p_step=1`。 |
| [`conv_cache_retire_select`](../../../rtl/npu/dma/cache/request/queue/conv_cache_retire_select.sv) | 按请求来源选择相应释放序号的单个位，来源的禁止释放标志为 1 时该位输出为 1。 |

## 响应和快照辅助模块

| 模块 | 功能与行为 |
|---|---|
| [`conv_cache_response_data_select`](../../../rtl/npu/dma/cache/request/response/conv_cache_response_data_select.sv) | 默认 `p_ways=2`、`p_width=128`。无命中时选择第 0 路，有多路命中时选择编号最高的路。 |
| [`conv_cache_direct_response`](../../../rtl/npu/dma/cache/request/response/conv_cache_direct_response.sv) | 已保存响应有效，或命中资格与任一路命中同时成立时，输出直接响应资格。 |
| [`conv_cache_snapshot_response`](../../../rtl/npu/dma/cache/request/response/conv_cache_snapshot_response.sv) | 已保存响应有效，或控制就绪、快照匹配、范围有效和任一路命中均成立时，输出响应资格。 |
| [`conv_cache_read_result_status`](../../../rtl/npu/dma/cache/request/response/conv_cache_read_result_status.sv) | 默认计数位宽 2。响应队列非空或同步读取结果有效时输出有效；成功与失败由队首错误位和同步读取结果分别形成。 |
| [`conv_cache_snapshot_fields`](../../../rtl/npu/dma/cache/request/snapshot/conv_cache_snapshot_fields.sv) | 默认 `p_set_width=4`、描述位宽 `131+p_set_width`。时钟上升沿保存请求字段、缺失状态、消费事件和组比较结果；`p_capture_range` 决定范围资格的保存方式。 |
| [`conv_cache_registered_equal`](../../../rtl/npu/dma/cache/request/snapshot/conv_cache_registered_equal.sv) | 默认比较 30 位，分组比较结果在上升沿保存后组合归约，无复位。 |
| [`conv_cache_snapshot_equal`](../../../rtl/npu/dma/cache/request/snapshot/conv_cache_snapshot_equal.sv) | 默认比较 30 位，按组组合比较并归约相等结果。 |
| [`conv_cache_snapshot_range`](../../../rtl/npu/dma/cache/request/snapshot/conv_cache_snapshot_range.sv) | 执行 32 位无符号小于比较。 |

![范围比较的内部结构](../figures/dma-cache/helper-conv_cache_snapshot_range.png)

图中参考比较与未知位检测仅用于仿真；[helper-conv_cache_snapshot_range.drawio](../figures/dma-cache/helper-conv_cache_snapshot_range.drawio) 保存可编辑图形。
## 辅助模块端口清单

以下列出缓存辅助模块的端口。每行描述一个信号，方向相对于所列模块；`1` 表示单比特，参数化位宽及参数默认值沿用 RTL 声明。
### 请求查询

位宽以 RTL 参数表达式表示，并列出参数默认值。方向均相对于对应模块。

#### conv_cache_demand_lookup

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_valid` | 输入 | 1 | 已保存的查询快照有效。 |
| `i_word_match` | 输入 | 1 | 快照字地址与缺失请求字地址匹配。 |
| `i_bypass` | 输入 | 1 | 选择旁路填充组号匹配结果。 |
| `i_demand_set_match` | 输入 | 1 | 普通缺失请求的组号匹配结果。 |
| `i_fill_set_match` | 输入 | 1 | 旁路填充组号匹配结果。 |
| `o_ready` | 输出 | 1 | 快照有效、字地址匹配且所选组号匹配时置位。 |

#### conv_cache_input_set_match

参数默认值：`p_set_width=4`，`p_line_shift=7`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_address` | 输入 | 32 | 用于计算哈希组号的字节地址。 |
| `i_index` | 输入 | 32 | 用于选择缓存组号的窗口索引。 |
| `i_indexed` | 输入 | 1 | 为 1 时选择窗口索引比较，否则选择地址哈希比较。 |
| `i_fill_set` | 输入 | `p_set_width` | 待比较的填充缓存组号。 |
| `o_match` | 输出 | 1 | 所选组号与填充组号的比较结果。 |

#### conv_cache_lookup_hit

参数默认值：`p_ways=2`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_bypass` | 输入 | 1 | 选择缓存旁路模式。 |
| `i_miss` | 输入 | 1 | 前台处于缺失处理状态。 |
| `i_filled` | 输入 | 1 | 缺失请求已经填充。 |
| `i_demand_ready` | 输入 | 1 | 缺失请求查询结果可用。 |
| `i_work_ready` | 输入 | 1 | 工作请求查询结果可用。 |
| `i_demand_hits` | 输入 | `p_ways` | 缺失请求各缓存路命中结果。 |
| `i_work_hits` | 输入 | `p_ways` | 工作请求各缓存路命中结果。 |
| `o_hit` | 输出 | 1 | 满足模式与状态条件的缺失请求或工作请求查询命中。 |

#### conv_cache_lookup_qualification

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_stored_conflict` | 输入 | 1 | 已保存来源的读写冲突。 |
| `i_stored_valid` | 输入 | 1 | 存储器读取结果的有效位。 |
| `i_preview_selected` | 输入 | 1 | 已选择预读来源。 |
| `i_preview_set_match` | 输入 | 1 | 预读组号与填充组号匹配。 |
| `i_preview_word_match` | 输入 | 1 | 预读字位置与填充字位置匹配。 |
| `i_data_write` | 输入 | 1 | 本周期写入缓存数据。 |
| `i_metadata_write` | 输入 | 1 | 本周期写入缓存元数据。 |
| `o_conflict` | 输出 | 1 | 已保存来源冲突，或所选预读与数据写入的组号和字位置均匹配。 |
| `o_valid` | 输出 | 1 | 已保存结果有效，或所选预读未受到同组元数据写入及同字数据写入的排除。 |

#### conv_cache_lookup_qualifier

参数默认值：`p_ways=2`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_bypass` | 输入 | 1 | 选择旁路填充结果。 |
| `i_miss` | 输入 | 1 | 前台处于缺失处理状态。 |
| `i_filled` | 输入 | 1 | 缺失请求已经填充。 |
| `i_demand_hits` | 输入 | `p_ways` | 缺失请求各缓存路的标签命中结果。 |
| `i_work_hits` | 输入 | `p_ways` | 工作请求各缓存路的标签命中结果。 |
| `o_demand_eligible` | 输出 | 1 | 缺失状态下，旁路已填充或普通模式有缓存路命中。 |
| `o_work_eligible` | 输出 | 1 | 非旁路、非缺失状态下工作请求有缓存路命中。 |

#### conv_cache_preview_set_match

参数默认值：`p_set_width=4`，`p_line_shift=7`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_request_address` | 输入 | 32 | 用于计算哈希组号的正式请求字节地址。 |
| `i_request_index` | 输入 | 32 | 正式请求的窗口索引。 |
| `i_windowed` | 输入 | 1 | 启用窗口索引模式。 |
| `i_index_valid` | 输入 | 1 | 正式请求的窗口索引有效。 |
| `i_saved_set` | 输入 | `p_set_width` | 预读快照保存的缓存组号。 |
| `o_match` | 输出 | 1 | 窗口模式且索引有效时比较索引，否则比较地址哈希组号。 |

#### conv_cache_tag_qualification

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_cache_active` | 输入 | 1 | 缓存已配置且有效位清除完成。 |
| `i_valid` | 输入 | 1 | 查询对应的有效位。 |
| `i_tag_match` | 输入 | 1 | 查询标签匹配。 |
| `i_fill_active` | 输入 | 1 | 填充传输正在进行。 |
| `i_fill_selected` | 输入 | 1 | 当前缓存路承担填充。 |
| `i_fill_set_match` | 输入 | 1 | 查询组号与填充组号匹配。 |
| `o_hit` | 输出 | 1 | 缓存有效、标签匹配且当前路和组未处于填充时置位。 |

#### conv_cache_work_lookup

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_valid` | 输入 | 1 | 当前查询有效。 |
| `i_bypass` | 输入 | 1 | 启用缓存旁路。 |
| `i_set_match` | 输入 | 1 | 查询组号匹配。 |
| `i_word_match` | 输入 | 1 | 查询字地址匹配。 |
| `i_snapshot_match` | 输入 | 1 | 查询快照与请求匹配。 |
| `o_ready` | 输出 | 1 | 查询有效且旁路时组号和字地址匹配，或普通模式下快照匹配。 |

#### conv_cache_demand_hit

参数默认值：`p_ways=2`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_bypass` | 输入 | 1 | 启用缓存旁路。 |
| `i_miss` | 输入 | 1 | 前台处于缺失处理状态。 |
| `i_filled` | 输入 | 1 | 缺失请求已经填充。 |
| `i_ready` | 输入 | 1 | 当前请求查询就绪。 |
| `i_hits` | 输入 | `p_ways` | 各缓存路命中结果。 |
| `o_hit` | 输出 | 1 | 缺失查询就绪且旁路已填充或普通模式存在缓存路命中。 |

### 请求队列、响应和快照

#### conv_cache_queued_read_select

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_miss` | 输入 | 1 | 前台正在处理缺失请求，优先选择缺失请求结果。 |
| `i_empty` | 输入 | 1 | 请求队列为空。 |
| `i_many` | 输入 | 1 | 请求队列包含多个条目。 |
| `i_fire` | 输入 | 1 | 当前需求请求被接收，选择消费后的候选结果。 |
| `i_input_valid` | 输入 | 1 | 当前输入请求有效。 |
| `i_result` | 输入 | 8（`[3:0][1:0]`） | 四组冲突和快照资格：索引 0 为队首，1 为下一项，2 为输入，3 为缺失请求。 |
| `o_result` | 输出 | 2 | 根据缺失状态、队列状态和接收事件选择的冲突与快照资格。 |

#### conv_cache_queued_preview

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_preview_selected` | 输入 | 1 | 前一拍同步读取了有效预读地址。 |
| `i_queue_empty` | 输入 | 1 | 正式请求队列为空。 |
| `i_foreground_idle` | 输入 | 1 | 前台读取状态空闲。 |
| `i_request_address` | 输入 | 32 | 正式请求的完整字节地址。 |
| `i_saved_address` | 输入 | 32 | 预读保存的完整字节地址。 |
| `i_set_match` | 输入 | 1 | 正式请求与预读快照的缓存组号相同。 |
| `i_saved_range` | 输入 | 1 | 预读时保存的范围结果；未知值使输出为 0。 |
| `o_match` | 输出 | 1 | 预读已选、队列为空、前台空闲且地址和组号匹配，并且范围结果为确定值。 |

#### conv_cache_request_qualification

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_available` | 输入 | 1 | 当前请求容量可用。 |
| `i_bypass` | 输入 | 1 | 启用缓存旁路。 |
| `i_snapshot_valid` | 输入 | 1 | 查询快照有效。 |
| `i_snapshot_match` | 输入 | 1 | 查询快照与请求匹配。 |
| `o_fire` | 输出 | 1 | 容量可用且旁路启用，或容量可用且快照有效并匹配时置位。 |

#### conv_cache_retire_decode

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_use_incoming` | 输入 | 1 | 选择正式输入请求的释放描述。 |
| `i_incoming` | 输入 | 32 | 正式输入释放描述：`[17:0]` 为行号、`[21:18]` 为右移量、`[22]` 为禁止释放标志。 |
| `i_saved` | 输入 | 32 | 已保存请求的释放描述，字段格式与 `i_incoming` 相同。 |
| `o_retire` | 输出 | 32 | 所选行号右移后的释放序号；禁止释放时为 `32'hffff_ffff`。 |

#### conv_cache_retire_select

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_use_incoming` | 输入 | 1 | 选择正式输入请求；过程条件未成立时选择已保存请求。 |
| `i_incoming_disabled` | 输入 | 1 | 正式输入请求禁止释放缓存行。 |
| `i_saved_disabled` | 输入 | 1 | 已保存请求禁止释放缓存行。 |
| `i_incoming_bit` | 输入 | 1 | 正式输入请求移位后的候选位。 |
| `i_saved_bit` | 输入 | 1 | 已保存请求移位后的候选位。 |
| `o_bit` | 输出 | 1 | 所选来源禁止释放时为 1，否则为该来源的候选位。 |

#### conv_cache_retire_shift

参数默认值：`p_step=1`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_row` | 输入 | 18 | 本级待移位的行号。 |
| `i_shift` | 输入 | 2 | 选择右移 `0`、`p_step`、`2*p_step` 或 `3*p_step` 位。 |
| `o_row` | 输出 | 18 | 本级右移后的行号；选择值含未知位时为未知值。 |

#### conv_cache_response_data_select

参数默认值：`p_ways=2`，`p_width=128`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_hits` | 输入 | `p_ways` | 各缓存路命中结果。 |
| `i_data` | 输入 | `p_ways*p_width`（`[p_ways-1:0][p_width-1:0]`） | 各缓存路完整响应数据。 |
| `o_data` | 输出 | `p_width` | 选择最高编号的命中路数据；没有高于 0 的命中路时选择第 0 路数据。 |

#### conv_cache_direct_response

参数默认值：`p_ways=2`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_saved_valid` | 输入 | 1 | 已完成响应有效。 |
| `i_hit_eligible` | 输入 | 1 | 当前命中满足直接响应条件。 |
| `i_hits` | 输入 | `p_ways` | 各缓存路命中结果。 |
| `o_valid` | 输出 | 1 | 已保存响应有效，或当前直接响应符合条件且存在命中。 |

#### conv_cache_read_result_status

参数默认值：`p_count_width=2`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_response_count` | 输入 | `p_count_width` | 已保存响应的数量。 |
| `i_saved_error` | 输入 | 1 | 已保存响应队首的错误状态。 |
| `i_read_valid` | 输入 | 1 | 同步 RAM 读出结果已经保存且有效。 |
| `o_valid` | 输出 | 1 | 存在已保存响应或有效同步读取结果。 |
| `o_success` | 输出 | 1 | 已保存响应队首无错误，或同步读取结果有效。 |
| `o_failure` | 输出 | 1 | 存在已保存响应且队首标记错误。 |

#### conv_cache_snapshot_response

参数默认值：`p_ways=2`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_saved_valid` | 输入 | 1 | 已完成响应有效。 |
| `i_control_ready` | 输入 | 1 | 当前控制状态允许返回响应。 |
| `i_snapshot_match` | 输入 | 1 | 查询快照与请求匹配。 |
| `i_range` | 输入 | 1 | 当前请求地址位于有效范围。 |
| `i_hits` | 输入 | `p_ways` | 各缓存路命中结果。 |
| `o_valid` | 输出 | 1 | 已完成响应有效，或控制允许、快照匹配、地址在范围内且存在命中。 |

#### conv_cache_snapshot_fields

参数默认值：`p_set_width=4`，`p_request_width=131+p_set_width`，`p_capture_range=0`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 请求字段及比较结果的上升沿采样时钟。 |
| `i_request` | 输入 | `p_request_width` | 待采样请求字段；最高 32 位为地址，`[3+:p_set_width]` 为组号，位 0 可提供范围结果。 |
| `i_fg_state` | 输入 | 2 | 前台状态；值为 1 表示缺失状态。 |
| `i_request_count` | 输入 | 1 | 单项请求队列占用状态。 |
| `i_req_fire` | 输入 | 1 | 当前请求消费事件。 |
| `i_lookup_input_valid` | 输入 | 1 | 输入请求可供查询。 |
| `i_preview_source_select` | 输入 | 1 | 查询输入选择预读来源。 |
| `i_work_word` | 输入 | 30（`[31:2]`） | 工作请求字地址。 |
| `i_demand_word` | 输入 | 30（`[31:2]`） | 缺失请求字地址。 |
| `i_expected_set` | 输入 | `p_set_width` | 缺失请求目标组号。 |
| `i_base` | 输入 | 32 | 有效地址范围起点，参与预读地址范围比较。 |
| `i_end` | 输入 | 32 | 有效地址范围终点，参与预读地址范围比较。 |
| `i_request_range` | 输入 | 1 | 正式输入请求的范围检查结果。 |
| `i_head_range` | 输入 | 1 | 队首请求的范围检查结果。 |
| `i_reference` | 输入 | 5 | 仅在 `ifndef SYNTHESIS` 下存在；控制输入含未知值时使用的四态参考结果。 |
| `o_request` | 输出 | `p_request_width` | 已采样请求高位字段和所选择的范围结果。 |
| `o_work_word_matches` | 输出 | 1 | 已采样工作请求的字地址匹配资格。 |
| `o_work_snapshot_matches` | 输出 | 1 | 已采样工作请求的字地址和组号匹配资格。 |
| `o_demand_word_matches` | 输出 | 1 | 按已采样前台状态及消费事件选择的缺失请求字地址匹配结果。 |
| `o_response_snapshot_ready` | 输出 | 1 | 工作快照匹配且范围检查通过。 |

#### conv_cache_registered_equal

参数默认值：`p_width=30`，`p_group_width=3`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 比较操作数的上升沿采样时钟。 |
| `i_a` | 输入 | `p_width` | 本次查询的第一个比较操作数。 |
| `i_b` | 输入 | `p_width` | 本次查询的第二个比较操作数。 |
| `o_equal` | 输出 | 1 | 最近采样边沿的两个操作数的完整相等结果。 |

#### conv_cache_snapshot_range

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_address` | 输入 | 32 | 待比较的字节地址。 |
| `i_bound` | 输入 | 32 | 无符号地址范围端点。 |
| `o_below` | 输出 | 1 | 地址无符号小于端点时置位。 |

#### conv_cache_snapshot_equal

参数默认值：`p_width=30`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `i_a` | 输入 | `p_width` | 第一个比较操作数。 |
| `i_b` | 输入 | `p_width` | 第二个比较操作数。 |
| `o_equal` | 输出 | 1 | 两个操作数逐组比较后的完整相等结果。 |
## 辅助模块结构图
### 释放序号解码

![释放序号解码结构](../figures/dma-cache/helper-conv_cache_retire_decode.png)

可编辑图源：[helper-conv_cache_retire_decode.drawio](../figures/dma-cache/helper-conv_cache_retire_decode.drawio)。

### 请求快照字段

![请求快照字段结构](../figures/dma-cache/helper-conv_cache_snapshot_fields.png)

可编辑图源：[helper-conv_cache_snapshot_fields.drawio](../figures/dma-cache/helper-conv_cache_snapshot_fields.drawio)。
