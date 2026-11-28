# 窗口缓存数据流与替换原理

本节描述 [`conv_windowed_cache`](../../../rtl/npu/dma/cache/conv_windowed_cache.sv) 及其 [`conv_cache_request_path`](../../../rtl/npu/dma/cache/request/conv_cache_request_path.sv) 的请求、查询、替换和填充过程。地址以字节为单位，`valid && ready` 在时钟上升沿完成传输。`LB=$clog2(LINE_BYTES)`，`SI=$clog2(SETS)`；代次比较使用低 `EPOCH_W=17-LB` 位。

## 缓存组织实例

以下实例采用 `SETS=4`、`WAYS=2`、`LINE_BYTES=16`、`READ_WIDTH=32`，满足模块的参数检查条件。每路有 4 个集合，每条数据行有 4 个 32 位字；标签宽度为 28 位，代次宽度为 13 位，替换顺序宽度为 32 位。

设窗口模式有效，`req_addr=0x00000128`、`req_window_index_valid=1`、`req_window_index=5`。行标签 `req_addr[31:4]` 为 `0x12`，窗口索引的低 2 位选择集合 1；行内偏移为 8 字节，选择第 2 个字的第 0 字节。假设集合 1 的路 1 有效且标签为 `0x12`，路 0 未命中，路 1 的第 2 个字为 `0x77665544`，则读取响应为 `rsp_data=0x77665544`。该字从低地址至高地址的字节依次为 `44`、`55`、`66`、`77`。所列数据和元数据值用于说明一次具体命中。

![请求地址和窗口索引的字段分解](../figures/dma-cache/example-address-fields.png)

[地址字段图源](../figures/dma-cache/example-address-fields.drawio) · [SVG](../figures/dma-cache/example-address-fields.svg)

![两路四集合缓存组织](../figures/dma-cache/example-organization-array.png)

[缓存组织图源](../figures/dma-cache/example-organization-array.drawio) · [SVG](../figures/dma-cache/example-organization-array.svg)

![窗口索引查询与命中示例](../figures/dma-cache/example-organization-lookup.png)

[窗口索引查询图源](../figures/dma-cache/example-organization-lookup.drawio) · [SVG](../figures/dma-cache/example-organization-lookup.svg)

## 请求、预读和有序响应

图示队列深度为 4，窗口模式有效，且 `p_preview_request=0`。请求 A、B、C 依次接收；A 的响应在队列中等待，B 在 `FG_MISS` 中处理，C 在请求队列中等待。此时三个请求尚未完成响应消费，因此 `outstanding_count=3`；处理中的 B 不在请求队列或响应队列中。

![请求和响应队列状态实例](../figures/dma-cache/example-queues-concrete.png)

[队列状态图源](../figures/dma-cache/example-queues-concrete.drawio) · [SVG](../figures/dma-cache/example-queues-concrete.svg)

![正式请求、预读与请求队列](../figures/dma-cache/detail-request-1-input.png)

[正式请求与预读图源](../figures/dma-cache/detail-request-1-input.drawio)

![查询来源、同步读取与工作资格](../figures/dma-cache/detail-request-2-lookup.png)

[查询快照图源](../figures/dma-cache/detail-request-2-lookup.drawio)

![响应来源、保存与消费](../figures/dma-cache/detail-request-3-response.png)

[响应来源图源](../figures/dma-cache/detail-request-3-response.drawio)

![请求接收资格与响应分支](../figures/dma-cache/detail-request-4-qualification.png)

[接收资格图源](../figures/dma-cache/detail-request-4-qualification.drawio)

![多项队列的同步读取与响应输出](../figures/dma-cache/detail-request-5-response-flow.png)

[响应输出图源](../figures/dma-cache/detail-request-5-response-flow.drawio)

正式请求由 `req_valid && req_ready` 接收，记为 `accepted_request`。请求描述包含地址、代次、释放顺序、进度、集合号、几何标志、事件首拍标志及地址范围结果。父模块在 `request_push` 时写入 `request_queue[request_tail]`；消费队首产生 `request_pop`。两个事件同时发生时，队列计数保持不变。

启用 `p_preview_request` 时，预读地址和索引可以先用于准备读取快照。`preview_valid` 本身不代表正式请求已被接收；预读内容被实际复用还要求已保存的预读状态与正式请求的地址、集合及资格匹配。`preview_active && req_fire` 成立时，可在正式接收周期直接处理该请求；否则 `accepted_request` 产生入队事件。查询快照失效或与工作请求不匹配时，相应工作请求等待快照准备。

响应按请求次序输出。`rsp_valid && rsp_ready` 产生 `consumed_response` 并释放在途名额；响应受下游阻塞时，已形成的响应可以保存到 `response_queue_data` 与 `response_queue_error`，直到消费。单项队列在响应队列非空时选择队列数据，否则可使用当前命中或普通响应；多项队列在 `read_result_valid` 时选择保存的同步读取结果，否则选择队列响应。两种直接响应路径的资格受参数与前台状态约束；存在多路命中时选取编号最高的命中路。

## 集合、标签和数据读取

![地址、集合号与查询快照](../figures/dma-cache/detail-lookup-address.png)

[地址与集合图源](../figures/dma-cache/detail-lookup-address.drawio)

![各路元数据、标签匹配与数据读取](../figures/dma-cache/detail-lookup-way.png)

[标签匹配与数据读取图源](../figures/dma-cache/detail-lookup-way.drawio)

正式请求地址为 `req_addr`。窗口模式且 `req_window_index_valid=1` 时，集合号取 `req_window_index` 的低 `SI` 位；其他情况下，集合号取 `(req_addr >> LB)` 与 `(req_addr >> (LB+SI))` 的低 `SI` 位异或。预读和预取分别使用自身的地址、索引及索引有效位，规则相同。标签比较使用完整行地址 `address[31:LB]`，位宽为 `32-LB`。

每路元数据提供标签和有效位。命中要求对应有效位为 1、标签与查询行地址相等；当前正在填充的同组同路被屏蔽。有效位的同组写入可以转发至查询结果。`epoch` 与 `rank` 用于替换决策，普通标签命中不要求比较这两个字段。读取数据的字地址由集合号和行内字偏移形成；每路 `conv_sdp_ram` 提供同步读取结果，再按选定命中路形成读取数据。

## 缺失、预取和填充

以下实例仍采用 4 个集合、2 路和 16 字节行，假设窗口索引为 1、需求地址为 `0x300`、代次为 7、进度为 5、解码后的释放顺序为 12，且缓存行完整位于配置范围内。两路均有效且代次相同，路 0 的 `rank=2` 小于进度，故选择路 0。图中 A、B、C 分别表示三条缓存行的数据字；无旁路、预取及并发命中或提示，四个完整数据字均成功返回。

![缺失时的集合状态](../figures/dma-cache/example-fill-before.png)

![填充期间的集合状态](../figures/dma-cache/example-fill-during.png)

![最后一拍成功后的集合状态](../figures/dma-cache/example-fill-after.png)

以上三幅图为同一张图的局部视图；完整过程见[填充状态总图](../figures/dma-cache/example-fill.png)、[可编辑图源](../figures/dma-cache/example-fill.drawio)和 [SVG](../figures/dma-cache/example-fill.svg)。外部读取请求和响应之间的等待周期可变。填充期间目标路存储的有效位仍为 1，但其查询有效结果被屏蔽；最后一个成功响应拍写入 `C3` 并提交元数据，图中末态尚未重查需求。

![预取描述的去重与入队](../figures/dma-cache/detail-fill-prefetch.png)

[预取去重图源](../figures/dma-cache/detail-fill-prefetch.drawio)

![缺失调度、替换路选择与发送资格](../figures/dma-cache/detail-fill-select.png)

[替换选择与发送图源](../figures/dma-cache/detail-fill-select.drawio)

![AXI 范围读取、填充提交与需求响应](../figures/dma-cache/detail-fill-commit.png)

[填充提交图源](../figures/dma-cache/detail-fill-commit.drawio)

非旁路需求缺失且地址位于配置范围内时形成需求候选；有需求候选时优先于预取候选。预取输入经过地址范围检查，并与当前填充、已有有效行和预取队列条目检查重复；重复或越界的候选不推入预取队列。预取候选还须满足队列、查询及填充资源等条件。

替换选择分为元数据读取和选择决定两个阶段。候选进入快照后，`select_stage_valid` 标记保存的候选；读取有效位、代次和替换顺序后形成 `select_way` 和 `select_decision_valid`。若候选组的元数据发生冲突，相关快照被取消或保持，避免基于失效结果发送填充。正式需求命中待替换路时，替换冲突也会阻止对应填充。

选择就绪后，填充状态进入 `F_REQ`，由 `conv_axi_span_reader` 通过 AXI 发出读取；请求被接收后进入 `F_DATA`。`span_rsp_valid && span_rsp_ready` 的每一拍按 `span_addr`、`span_data` 和 `span_strb` 写入 `fill_way` 对应的数据存储。目标路在填充期间不会作为有效命中路使用。最后一个有效响应拍产生 `metadata_fill`；此前累计错误或当前 `span_error` 为 1 时，`metadata_fill_good=0`，目标有效位不会被置为有效；成功完成时提交标签、有效位、代次与替换顺序。需求缺失随后按查询或错误路径形成有序响应。

## 替换规则与示例

![代次、替换顺序与替换选择](../figures/dma-cache/detail-lookup-replacement.png)

[代次与替换顺序图源](../figures/dma-cache/detail-lookup-replacement.drawio)

在非窗口模式下，先选择 `select_ranks` 最大的路；相同值选择编号较高的路。窗口模式在此基础上，优先选择满足下列任一条件的有效路：其代次不同于候选代次；或者代次相同且该路 `rank < select_progress`。预取候选的异代条件还要求该路代次不同于当前需求代次。若多路满足窗口条件，选择编号最低的路；存在无效路时，再以编号最低的无效路覆盖前述结果。

例如，设两路均有效，候选为需求填充，候选代次为 7，进度为 30：路 0 的代次为 6、`rank=100`，路 1 的代次为 7、`rank=20`。路 0 因代次不同而符合窗口条件，路 1 因 `20 < 30` 而符合窗口条件；两者中选择编号较低的路 0。若路 1 无效，则无效路优先，最终选择路 1。若候选改为预取且当前需求代次为 6，路 0 的异代条件因等于需求代次而不成立，此时路 1 仍可因同代且 `20 < 30` 被选择。

实际请求的 `retire` 和 `progress` 由上游提供。窗口模式下，填充与命中时分别使用 `fill_retire` 和解码后的当前请求释放顺序作为元数据 `rank`。当 `p_defer_retire_shift=0` 时，释放字段直接使用；为 1 时，字段 `[17:0]` 按 `[21:18]` 右移，位 22 为 1 表示释放顺序为 `32'hffff_ffff`。上述数值仅用于说明组合选择规则。
