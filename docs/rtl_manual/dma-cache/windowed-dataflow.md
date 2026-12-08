# 窗口缓存数据流与替换原理

本节描述 [`conv_windowed_cache`](../../../rtl/npu/dma/cache/conv_windowed_cache.sv) 及其 [`conv_cache_request_path`](../../../rtl/npu/dma/cache/request/conv_cache_request_path.sv) 的请求、查询、替换和填充过程。地址以字节为单位，`valid && ready` 在时钟上升沿完成传输。`LB=$clog2(LINE_BYTES)`，`SI=$clog2(SETS)`；通道分段编号比较使用低 `EPOCH_W=17-LB` 位。整体设计与字段来源见[窗口缓存复用原理](../design/window-cache-reuse.md)。

`epoch` 表示通道分段编号：前端在非短像素条件下以通道组偏移与通道偏移之和乘以每个元素的字节数，再除以 `LINE_BYTES` 并向下取整；短像素条件下取 0。它表示输入通道的位置。`progress` 表示所处理请求服务的输出行号，结果图的行从上到下自 0 编号。窗口模式下，解码后的 `retire` 与保存的 `rank` 表示建议保留截止的输出行号，供缓存替换选择参考。输入行、输出行与缓存集合等位置概念见[窗口缓存复用原理](../design/window-cache-reuse.md)。

启用行号计算时，短像素模式会在 `retire` 计算中额外保留一个输出行，结果不超过 `output_h-1`。例如 5×5 输入、3×3 卷积核、步长 1、无补零、每个像素 8 字节且缓存行 16 字节时，输入行 1 实际用于输出行 0 和 1，建议保留至输出行 2；输入行 2 的保留参考也为 2。

## 缓存组织实例

以下实例采用 `SETS=4`、`WAYS=2`、`LINE_BYTES=16`、`READ_WIDTH=32`，满足模块的参数检查条件。每路有 4 个集合，每条数据行有 4 个 32 位字；标签宽度为 28 位，通道分段编号宽度为 13 位，替换顺序宽度为 32 位。

设窗口模式有效，`req_addr=0x00000128`、`req_window_index_valid=1`、`req_window_index=5`。行标签 `req_addr[31:4]` 为 `0x12`，窗口索引的低 2 位选择集合 1；行内偏移为 8 字节，选择编号为 2 的数据字及其编号为 0 的字节，编号均从 0 开始。假设集合 1 的路 1 有效且标签为 `0x12`，路 0 未命中，路 1 的编号为 2 的数据字为 `0x77665544`，则读取响应为 `rsp_data=0x77665544`。该字从低地址至高地址的字节依次为 `44`、`55`、`66`、`77`。所列数据、标签和有效状态用于说明一次具体命中。

![请求地址和窗口索引的字段分解](../figures/dma-cache/example-address-fields.png)

[地址字段图源](../figures/dma-cache/example-address-fields.drawio) · [SVG](../figures/dma-cache/example-address-fields.svg)

下图分别展示两路缓存的标签、状态与数据字。相同的 `set` 编号对应同一行。

![路 0 的标签与状态](../figures/dma-cache/example-organization-way0-state.png)

![路 0 的数据字](../figures/dma-cache/example-organization-way0-data.png)

![路 1 的标签与状态](../figures/dma-cache/example-organization-way1-state.png)

![路 1 的数据字](../figures/dma-cache/example-organization-way1-data.png)

以上为[缓存组织总图](../figures/dma-cache/example-organization-array.png)的局部视图；[可编辑图源](../figures/dma-cache/example-organization-array.drawio) · [SVG](../figures/dma-cache/example-organization-array.svg)。

## 请求、预读和有序响应

图示队列深度为 4，窗口模式有效，且 `p_preview_request=0`。请求 A、B、C 依次接收；A 的响应在队列中等待，B 在 `FG_MISS` 中处理，C 在请求队列中等待。此时三个请求尚未完成响应消费，因此 `outstanding_count=3`；处理中的 B 不在请求队列或响应队列中。

![请求和响应队列状态实例](../figures/dma-cache/example-queues-concrete.png)

[队列状态图源](../figures/dma-cache/example-queues-concrete.drawio) · [SVG](../figures/dma-cache/example-queues-concrete.svg)

以下流程图按条件和动作说明请求处理；箭头表示逻辑关系，相邻动作可以在同一时钟边沿发生。

![正式请求接收流程](../figures/dma-cache/flow-request-accept.png)

[请求接收图源](../figures/dma-cache/flow-request-accept.drawio) · [SVG](../figures/dma-cache/flow-request-accept.svg)

![工作请求查询流程](../figures/dma-cache/flow-request-query.png)

[请求查询图源](../figures/dma-cache/flow-request-query.drawio) · [SVG](../figures/dma-cache/flow-request-query.svg)

![响应输出和接收流程](../figures/dma-cache/flow-response-handshake.png)

[响应输出图源](../figures/dma-cache/flow-response-handshake.drawio) · [SVG](../figures/dma-cache/flow-response-handshake.svg)

正式请求由 `req_valid && req_ready` 接收，记为 `accepted_request`。请求描述包含地址、通道分段编号、建议保留截止的输出行号、请求服务的输出行号、集合号、几何标志、是否为本次几何事件第一个请求的标志，以及地址范围检查结果。父模块在 `request_push` 时写入 `request_queue[request_tail]`；处理队首请求时产生 `request_pop`。两个事件同时发生时，队列计数保持不变。

启用 `p_preview_request` 时，预读地址和索引可以先用于准备读取快照。`preview_valid` 本身不代表正式请求已被接收；实际复用预读内容时，还要检查已保存的预读状态与正式请求的地址、集合及有效条件是否匹配。`preview_active && req_fire` 成立时，可在正式接收周期直接处理该请求；否则 `accepted_request` 产生入队事件。查询快照失效或与工作请求不匹配时，相应工作请求等待快照准备。

响应按请求次序输出。`rsp_valid && rsp_ready` 产生 `consumed_response` 并释放在途名额；响应受下游阻塞时，已形成的响应可以保存到 `response_queue_data` 与 `response_queue_error`，直到下游接收。单项队列在响应队列非空时选择队列数据，否则可使用当前命中或普通响应；多项队列在 `read_result_valid` 时选择保存的同步读取结果，否则选择队列响应。是否允许使用这两种直接响应路径，由参数与前台状态决定；存在多路命中时选取编号最高的命中路。

## 集合、标签和数据读取

正式请求地址为 `req_addr`。窗口模式且 `req_window_index_valid=1` 时，集合号取 `req_window_index` 的低 `SI` 位；其他情况下，集合号取 `(req_addr >> LB)` 与 `(req_addr >> (LB+SI))` 的低 `SI` 位异或。预读和预取分别使用自身的地址、索引及索引有效位，规则相同。标签比较使用完整行地址 `address[31:LB]`，位宽为 `32-LB`。

每路缓存标签及状态记录提供标签和有效位。命中要求对应有效位为 1、标签与查询行地址相等；当前正在填充的同组同路被屏蔽。有效位的同组写入可以转发至查询结果。`epoch` 与 `rank` 用于替换决策，普通标签命中不要求比较这两个字段。读取数据的字地址由集合号和行内字偏移形成；每路 `conv_sdp_ram` 提供同步读取结果，再按选定命中路形成读取数据。

## 缺失、预取和填充

以下实例仍采用 4 个集合、2 路和 16 字节行，假设窗口索引为 1、需求地址为 `0x300`、通道分段编号为 7、请求服务的输出行号为 5、解码后建议保留截止的输出行号为 12，且缓存行完整位于配置范围内。两路均有效且通道分段编号相同，路 0 保存的 `rank=2` 小于请求服务的输出行号 5，故选择路 0。图中 A、B、C 分别表示三条缓存行的数据字；无旁路、预取及并发命中或提示，四个完整数据字均成功返回。

![缺失时的集合状态](../figures/dma-cache/example-fill-before.png)

![填充期间的集合状态](../figures/dma-cache/example-fill-during.png)

![最后一拍成功后的集合状态](../figures/dma-cache/example-fill-after.png)

以上三幅图为同一张图的局部视图；完整过程见[填充状态总图](../figures/dma-cache/example-fill.png)、[可编辑图源](../figures/dma-cache/example-fill.drawio)和 [SVG](../figures/dma-cache/example-fill.svg)。外部读取请求和响应之间的等待周期可变。填充期间目标路存储的有效位仍为 1，但其查询有效结果被屏蔽；最后一个成功响应拍写入 `C3` 并提交缓存标签及状态记录，图中末态尚未重查需求。

![预取接收与去重流程](../figures/dma-cache/flow-prefetch-offer.png)

[预取接收图源](../figures/dma-cache/flow-prefetch-offer.drawio) · [SVG](../figures/dma-cache/flow-prefetch-offer.svg)

![预取队列发送流程](../figures/dma-cache/flow-prefetch-dispatch.png)

[预取发送图源](../figures/dma-cache/flow-prefetch-dispatch.drawio) · [SVG](../figures/dma-cache/flow-prefetch-dispatch.svg)

![需求缺失的填充启动流程](../figures/dma-cache/flow-fill-start.png)

[填充启动图源](../figures/dma-cache/flow-fill-start.drawio) · [SVG](../figures/dma-cache/flow-fill-start.svg)

![外部读取与填充完成流程](../figures/dma-cache/flow-fill-data.png)

[填充数据图源](../figures/dma-cache/flow-fill-data.drawio) · [SVG](../figures/dma-cache/flow-fill-data.svg)

非旁路需求缺失且地址位于配置范围内时形成需求候选；准备新的填充候选时，符合条件的需求候选先于预取候选。已经保存的预取快照是否发送，还须检查发送条件和访问冲突。预取输入经过地址范围检查，并与当前填充、已有有效行和预取队列条目检查重复；重复或越界的候选不推入预取队列。预取候选还须满足队列、查询及填充资源等条件。

预取查询结果可用要求 `offer_checked && incoming_lookup_ready && (!offer_next_fragment_q || next_lookup_ready)`。预取队列满时，缓存继续检查候选；若候选变为重复或越界，即使没有空位也可结束该候选。

替换选择分为读取缓存标签及状态记录和选择决定两个阶段。候选进入快照后，`select_stage_valid` 标记保存的候选；读取有效位、通道分段编号和替换顺序后形成 `select_way` 和 `select_decision_valid`。若候选组的缓存标签及状态记录发生访问冲突，相关快照被取消或保持，避免基于失效结果发送填充。正式需求命中待替换路时，替换冲突也会阻止对应填充。

选择就绪后，填充状态进入 `F_REQ`，由 `conv_axi_span_reader` 通过 AXI 发出读取；请求被接收后进入 `F_DATA`。`span_rsp_valid && span_rsp_ready` 的每一拍按 `span_addr`、`span_data` 和 `span_strb` 写入 `fill_way` 对应的数据存储。目标路在填充期间不会作为有效命中路使用。最后一个有效响应拍产生 `metadata_fill`；此前累计错误或当前 `span_error` 为 1 时，`metadata_fill_good=0`，目标有效位不会被置为有效；成功完成时提交标签、通道分段编号与替换顺序，非旁路填充同时将有效位置 1。需求缺失随后按查询或错误路径形成有序响应。

## 替换规则与示例

![替换路选择流程](../figures/dma-cache/flow-replacement-choice.png)

[替换路选择图源](../figures/dma-cache/flow-replacement-choice.drawio) · [SVG](../figures/dma-cache/flow-replacement-choice.svg)

替换选择按以下顺序确定：先选编号最低的无效路；没有无效路时，窗口模式选择编号最低且满足窗口条件的有效路；若以上条件均不满足，选择 `rank` 最大的路，相等时选择编号较高的路。

窗口条件包括：保存的通道分段编号与候选编号不同；或者编号相同且 `rank < select_progress`，也就是建议保留截止的输出行号小于选择阶段保存的请求服务输出行号。预取候选在检查编号不同的条件时，还要求该路编号不同于保存的需求编号 `demand_epoch`。这一额外检查影响窗口条件的优先选择；如果没有路符合窗口条件，最大 `rank` 的选择仍可能选中保存需求编号的路。缓存行被覆盖后如果再次需要，对应请求可再次从外部读取。

例如，设两路均有效，候选为需求填充，候选通道分段编号为 7，请求服务的输出行号为 30：路 0 的通道分段编号为 6、`rank=100`，路 1 的通道分段编号为 7、`rank=20`。路 0 因编号不同而符合窗口条件，路 1 因 `20 < 30` 而符合窗口条件；两者中选择编号较低的路 0。若路 1 无效，则无效路优先，最终选择路 1。若候选改为预取且保存的需求编号为 6，路 0 的编号不同条件因等于需求编号而不成立，此时路 1 仍因编号相同且 `20 < 30` 被选择。

实际请求的 `retire` 和 `progress` 由上游提供。窗口模式下，成功填充将 `fill_retire` 写入 `rank`，命中将本请求解码后的 `retire` 直接写入 `rank`。当 `p_defer_retire_shift=0` 时，`retire` 字段直接使用；为 1 时，字段 `[17:0]` 按 `[21:18]` 右移，位 22 为 1 时解码结果为 `32'hffff_ffff`。非窗口模式下，`rank` 可保存下一次使用位置的预测顺序。上述数值用于说明替换选择。
