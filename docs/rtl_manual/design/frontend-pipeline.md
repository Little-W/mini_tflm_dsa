# 卷积前端如何同时处理输出与后续请求

[设计解读索引](README.md) · [上一篇：窗口缓存与复用](window-cache-reuse.md)

## 1. 阅读范围与时钟

本专题说明卷积前端怎样在一次输出尚未结束时准备后续工作。
讨论范围包括描述符接收、地址准备、请求保存、缓存查询、读取返回和数据写出。
这些阶段都在 `clk` 上升沿保存状态；决定本次操作是否执行的条件在上升沿之前计算完成。
下文的“当前周期”指相邻两个上升沿之间的时间。

主要源码包括 [conv_im2col_frontend.sv](../../../rtl/npu/conv/im2col/conv_im2col_frontend.sv)、[conv_im2col_descriptor.sv](../../../rtl/npu/conv/im2col/descriptor/conv_im2col_descriptor.sv)、[conv_im2col_request_pipeline.sv](../../../rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_pipeline.sv)、[conv_im2col_stream.sv](../../../rtl/npu/conv/im2col/stream/conv_im2col_stream.sv) 和 [conv_windowed_cache.sv](../../../rtl/npu/dma/cache/conv_windowed_cache.sv)。
缓存请求处理的具体条件见 [conv_cache_request_path.sv](../../../rtl/npu/dma/cache/request/conv_cache_request_path.sv)。

本专题以 [axi_dual_block_dma.sv](../../../rtl/npu/dma/block/axi_dual_block_dma.sv) 中的实例作为集成配置：

| 参数 | 实例值 | 对周期安排的作用 |
|---|---:|---|
| `REGISTER_DESCRIPTOR` | 1 | 接收描述符后先保存，满足开始条件时再作为当前运行项。 |
| `REGISTER_ROW_ADDRESS` | 1 | 提前保存下一输出行地址及相关信息。 |
| `REGISTER_CACHE_REQUEST` | 1 | 使用请求寄存器，并允许缓存预读。 |
| `CACHE_RESPONSE_DEPTH` | 2 | 请求队列和响应队列各有两个保存位置。 |

前端模块自身默认值分别为 `0`、继承前者、`1` 和 `1`。
下文采用上表中的 DMA 实例设置，并在各算例中列出外部接口条件。

## 2. 为什么先保存描述，再开始执行

描述符输入由 `tile_valid && tile_ready` 接收。
在寄存描述符配置下，接收边沿保存准备项，并将 `tile_prepared_valid` 置高。
当前运行项仍可继续输出，准备项不必等待当前项完全结束才开始计算候选。

接收描述符时，硬件先保留输入字段和准备结果。
等到允许开始处理下一个分块时，这些已保存的内容才成为新的运行项；下文将这一切换称为提交。
当前项的最后一次输出与下一准备项提交可以发生在同一边沿。
同一边沿还可接收新的准备项：有效位更新中，接收新项优先于仅清除已提交项。
具体赋值顺序见 [conv_im2col_descriptor.sv](../../../rtl/npu/conv/im2col/descriptor/conv_im2col_descriptor.sv)。

`tile_ready` 由配置准备状态、运行阶段、描述符保存位置是否空闲、能否快速复用已有结果以及输出接收条件共同决定。
当前项处于最后一行，且当前传输到达最后一列时，输出已有数据或补零都需要 `wr_ready`；等待缓存返回时还需要 `cache_rsp_success`。
有空闲准备位置时，符合快速条件的后续描述符还可以在最后一次输出前进入准备阶段。
这些条件由 [conv_descriptor_run_admission.sv](../../../rtl/npu/conv/im2col/descriptor/admission/conv_descriptor_run_admission.sv) 与 [conv_descriptor_phase_context.sv](../../../rtl/npu/conv/im2col/descriptor/admission/conv_descriptor_phase_context.sv) 形成。

在集成配置下，`descriptor_commit_eligible = tile_prepared_valid && !error`。
状态为空闲，或当前正在进行最后一次输出传输时，可以开始选择下一个描述符的状态。
集成配置并行计算是否允许提交，并通过 `admission_o_commit` 控制描述符模块的 `i_commit_request`。
没有准备项，或已经发生累计错误时，不能将准备项作为有效运行项提交。

## 3. 提前计算几个可能使用的地址

请求地址可能来自当前运行位置、下一核位置、下一输出行、连续位置或输入描述符。
[conv_im2col_request_context.sv](../../../rtl/npu/conv/im2col/request/context/conv_im2col_request_context.sv) 并行准备地址、像素位置、输入行、窗口索引及相关字段。
这些地址及相关信息先分别计算，最后根据接收条件选出本次使用的一组结果，缩短最终选择所需的计算时间。

下一行地址由 [conv_im2col_row_request.sv](../../../rtl/npu/conv/im2col/request/conv_im2col_row_request.sv) 提前准备。
集成配置启用该寄存阶段；行起点有效、坐标有效且当前分块不使用逐项几何计算时，准备结果可供下一行请求使用。
输出被接收时，还可选取已提前算出两个位置的地址，供后续连续输出使用。
新配置或错误会清除行请求有效位。

核位置与行位置在输出周期内分别准备。
输出尚未被接收时，这些候选可以变化，但实际运行计数和地址更新受传输条件保护。
这使地址准备与当前输出并行，又保留了数据与位置之间的对应关系。

## 4. 请求寄存器怎样允许连续推进

请求寄存器的保存条件为：

```text
capture_ready = !o_pending || i_cache_ready || i_cancel
```

`o_pending=0` 时，请求位置可保存新项。
已有请求被缓存接收，或该请求因已有数据字可用而取消时，同一边沿也可保存下一次请求。
集成配置下，缓存正式请求有效为 `o_pending && !i_cancel`。
地址、索引有效位和索引格式在相应写入许可成立时保存；描述当前事件的字段使用单独写入许可。
连续行提前读取期间，后者可以保持，避免后续候选覆盖当前事件的信息。

当保存项目有效、缓存不就绪且没有取消时，`capture_ready=0`。
此时请求有效位和保存地址保持；正式请求继续等待缓存接收。
缓存接收旧请求与前端保存新请求可以在同一边沿发生。
这项重叠由实际 `i_cache_ready`、请求有效和来源选择条件共同限制。

请求寄存器的接收、保持和更新见[请求保存流程](../figures/conv-request/request-pending-flow.png)。
另见[可编辑图源](../figures/conv-request/request-pending-flow.drawio)。

### 4.1 请求位置被缓存阻塞的示例

下表与 [请求保存时序图](../figures/conv-request/request-slot-handshake.png) 对应。
可编辑时序源为 [request-slot-handshake.json5](../figures/conv-request/request-slot-handshake.json5)。
设 `p_registered=1`，没有错误、取消、提前请求或连续行请求；缓存就绪时间按下表给定。
数字表示时钟上升沿，表内描述在该边沿采样的条件和边沿后的结果。

| 上升沿 | 边沿前的条件 | 边沿后的结果 |
|---:|---|---|
| 1 | `i_request_valid=0`，请求位置为空。 | 没有有效请求；地址值不用于传输。 |
| 2 | `i_request_valid=1`、`o_request_ready=1`，待保存的地址为 A。 | 保存 A，`o_pending=1`，`o_cache_valid=1`。 |
| 3 | `i_cache_ready=0`，没有取消。 | A 和请求有效位保持。 |
| 4 | `i_cache_ready=0`，没有取消。 | A 和请求有效位继续保持。 |
| 5 | `i_cache_ready=1`、`o_cache_valid=1`，没有新请求。 | 缓存接收 A，请求有效位清零。 |
| 6 | 请求位置为空。 | 前端可保存后续请求。 |

该表展示请求寄存器在缓存暂停接收期间保持地址，之后恢复传输的过程。
在第 5 个边沿，如果新的请求有效并满足写入条件，硬件可以在缓存接收 A 的同时保存该新请求。

## 5. 缓存预读与正式请求

前端连接 `preview_valid_q`、`request_addr_q` 和窗口索引到缓存预读输入。
正式请求则使用 `cache_port_valid && cache_port_ready` 完成接收。
预读用于提前发起同步标签和数据读取；它不单独构成正式接收。

请求流水中的 `o_preview_valid` 来源是 `preview_next`。
启用请求寄存器后，`o_capture_ready=1` 时该值可为高，用来提前准备某个地址的读取结果。
正式接收请求仍由 `cache_port_valid && cache_port_ready` 确定。

缓存保存上一个边沿是否选用了预读地址。
当队列深度为 2 时，快速使用预读结果的条件包括：先前选用了预读地址、请求队列为空、当前请求控制状态为空闲、正式地址和保存地址相同、组号匹配，且保存的范围检查结果为确定值。
正式请求仍须满足 `req_valid && req_ready`。
请求数量及已保存的查询信息均满足处理条件时，缓存直接使用匹配的预读结果；其他请求则经过队列等待处理。
对应条件见 [conv_cache_request_path.sv](../../../rtl/npu/dma/cache/request/conv_cache_request_path.sv)。

标签或数据读取与填充写入发生冲突时，不能无条件使用该次提前读取。
缓存通过 `spec_read_conflict` 控制存储器是否读取，并在允许使用结果之前检查填充位置。
准备好的数据还须通过地址、组号、范围及有效状态检查，才可作为当前请求的成功数据。
参见[缓存请求逐步查询流程](../figures/dma-cache/flow-request-query.png)。

## 6. 命中、缺失和返回

### 6.1 命中

保存字已经覆盖所需位置时，前端可继续使用该字，不必为每个输出重新访问缓存。
缓存查询需要检查保存的查询信息是否有效、地址及组号是否相同、标签是否有效、地址是否在范围内，以及是否有空闲读取位置。
队列深度为 2 时，符合 `read_result_capture` 的正式请求会在接收边沿记录本次同步读取有效。
下一周期可由 `read_result_valid` 提供成功响应；受阻时，结果可转入响应队列。
其他命中情况也可以使用预先保存的查询结果，并根据相应的容量与状态条件返回数据。

前端的 `wr_valid` 在 `STREAM`、`ZERO_STREAM`，或 `WAIT_WORD && cache_rsp_success` 时为高。
因此处于 `WAIT_WORD` 且缓存成功响应有效时，当前返回字可在同周期参与输出。
实际输出接收仍要求 `wr_ready`。
成功响应的接收条件为 `WAIT_WORD && wr_ready`；错误响应另有错误处理条件。

### 6.2 缺失

正式请求完成查询而未命中时，负责处理当前请求的控制状态进入 `FG_MISS`，并保存请求地址、组号和范围。
填充选择满足可用位置、冲突和容量条件后，进入读取请求阶段。
[conv_axi_span_reader.sv](../../../rtl/npu/conv/axi_read/conv_axi_span_reader.sv) 将字节范围组织为 AXI 读取，并处理页边界与非对齐边界。
地址接收、返回数据和最终完成分别受外部 `arready`、`rvalid`、`rready` 与 `rlast` 影响。
缺失处理时间包括内部选择与查询周期，以及外部接口的等待周期。

填充期间既有请求、响应、预取和选择操作共享有限的缓存资源。
例如，正在填充的相应位置不能被当作完整有效命中；存储器读写冲突也会限制提前读取。
填充成功并使所需位置可读后，当前请求继续读取并返回对应数据。
发生读取错误时，缓存产生失败响应，前端记录错误并停止把该响应当作有效写出数据。

## 7. 输出当前数据的同时准备下一请求

以下示例使用本专题的集成参数，且不启用错误、取消或描述符提交。
假设当前前端已经处于 `WAIT_WORD`，请求 A 的成功响应在边沿 N 前有效。
假设 A 的当前输出会跨到另一个缓存字、下一地址 B 已准备完成，并满足 `stream_request_eligible`。
这些条件用于说明允许发生的重叠，B 的命中与外部等待由后续实际条件决定。

| 上升沿 | 边沿前的条件 | 本边沿与后续状态 |
|---:|---|---|
| N−1 | A 尚未返回，`wr_valid=0`。 | 前端继续等待，同时准备 B 的地址。 |
| N | `cache_rsp_success=1`、`wr_ready=1`，且 B 满足请求条件、`cache_req_ready=1`。 | 在这个上升沿接收 A 的输出，并将 B 保存到请求寄存器。 |
| N+1 | B 的 `cache_port_valid=1`，假设缓存 `cache_port_ready=1`。 | 缓存正式接收 B；预先保存的查询结果满足地址和容量条件时直接处理，否则先排队或重新查询。 |
| N+k | 假设 B 的成功响应可用，且 `wr_ready=1`。 | B 对应输出可被接收；`k` 由查询、冲突和必要时的外部读取决定。 |

![输出 A 的同时保存 B，并在下一个上升沿由缓存接收 B](../figures/design/frontend-overlap.png)

图中把 `N` 取为 2。第二个上升沿之前，A 的成功状态与输出接收条件均有效，B 的请求也已准备好；该边沿接收 A 并保存 B。随后 `cache_port_valid` 变为 1，在第三个上升沿由缓存接收 B。
[可编辑时序源](../figures/design/frontend-overlap.json5) · [SVG 图片](../figures/design/frontend-overlap.svg) · [离线查看](../figures/design/frontend-overlap.html)

第 N 行还要求当前输出不被描述符提交条件覆盖，且 B 未被提前发出或取消。
如果 `cache_req_ready=0`，运行状态选择保留 `FETCH`，后续再发出所需读取。
如果 `wr_ready=0`，成功返回保持等待，当前输出和运行位置不因本次传输推进。
具体条件见 [conv_im2col_request_control.sv](../../../rtl/npu/conv/im2col/stream/request_control/conv_im2col_request_control.sv) 和 [conv_im2col_stream_control.sv](../../../rtl/npu/conv/im2col/stream/control/conv_im2col_stream_control.sv)。

## 8. 快速描述符、跨字与换行

快速描述符可以复用已准备坐标或地址。
启用描述符寄存时，快速提交先进入 `DESCRIPTOR_CHECK`。
检查周期依据第一个数据字是否仍在等待、是否需要补零、是否命中已保存或刚返回的数据字，选择等待、输出或读取。
已有数据字可用或需要补零时，可以减少第一次输出之前的等待。
非快速描述符先计算位置、通道和卷积核坐标，再计算输入坐标与地址。

符合提前读取条件的输入描述符可在接收边沿同时准备第一个数据字的读取请求。
条件包括已准备的坐标和地址有效、无需补零、已有字未命中、行列数有效、请求范围有效以及请求寄存器可接收。
硬件会单独记录是否已经请求第一个数据字；该描述开始执行后，继续等待这个请求的结果。
先前描述的数据能够用一次输出传输和一个数据字处理完时，下一个描述才可能继续使用该字。
详细条件见 [conv_descriptor_read_state.sv](../../../rtl/npu/conv/im2col/descriptor/address/conv_descriptor_read_state.sv)。

同一数据字内的后续列使用已有字继续输出。
需要读取另一个数据字时，如果当前输出已被接收，并且满足下一次读取的条件，就可以在同一个上升沿保存新请求。
请求接收后进入 `WAIT_WORD`；未能接收则进入 `FETCH`，等待请求位置可用。
跨字检查同时考虑输入格式、当前地址低位和本次输出实际覆盖的通道。

行末优先选择下一行路径。
最后一行完成后返回空闲。对于其他行，如果已保存的下一行起始地址有效，且当前分块无需逐项计算坐标，就可以选择输出零、继续使用已有字或请求下一个字。
如果只保存了下一行坐标，就继续计算地址；两类已准备信息都不可用时，重新计算坐标。
因此提前保存下一行地址只在对应有效条件成立时消除等待。

连续行提前读取还要求特定输入格式与范围。
例如，输入为 8 位、组偏移为零、水平步长为一、输入地址按读取字对齐，且分块列数和有效列数与读取字节数匹配。
第一次读取需要处于同一输出行，后续读取需要处于分块和图像范围内。
该路径的确切条件见 [conv_im2col_row_lookahead.sv](../../../rtl/npu/conv/im2col/request/row_lookahead/conv_im2col_row_lookahead.sv)。

## 9. 接收端暂停或队列已满时怎样等待

集成配置的缓存 `req_ready` 要求缓存已配置、没有清除过程且当前没有配置输入。
已接收但响应尚未完成传输的请求数低于 `DEMAND_DEPTH`，或同一周期已有响应被接收时，才有容量接收新需求。
非窗口模式还要求当前没有未完成请求，或者同一周期接收了一个响应。缓存按这些条件决定是否接收下一次请求。

在 `WAIT_WORD`、`STREAM` 或 `ZERO_STREAM` 中，运行状态通常只在错误或输出接收时更新。
`wr_ready=0` 时，前端等待接收端就绪，并保持对应的输出位置与运行计数。
错误响应可以按错误处理条件被接收，前端的 `error` 还会使缓存响应接收保持开启，以处理已进入缓存的响应。
错误会清除提前请求相关状态，并抑制新的正常请求有效。

预取是独立于需求的后续数据准备。
预取阶段先计算后续位置的坐标和地址，满足预取接收条件后才进入缓存的预取队列。
预取队列、已有填充、需求请求及同组资源冲突会限制其推进。
提前准备可以与当前输出重叠，但需求缺失、读写冲突及队列容量仍可能产生等待。
坐标、地址及候选输出的逐阶段处理见[预取计算流程](../figures/conv-request/prefetch-phase-flow.png)。

普通图像描述符与窗口请求共享同一前端入口，输入选择条件见 [axi_dual_block_dma.sv](../../../rtl/npu/dma/block/axi_dual_block_dma.sv)。
前端输出之后还有独立输出寄存器，其 `fe_input_ready = !fe_output_valid || fe_output_ready`。
该寄存器可在旧输出被接收的同一边沿保存新输出；窗口侧暂停时保持已保存的数据与位置。
这个输出寄存器与缓存内部的响应队列处于不同位置，容量和接收条件应分别检查。

## 10. 核对一段运行时序

1. 确定实际实例参数、配置完成条件和输入格式。
2. 找出 `tile_valid && tile_ready` 与准备项提交各自发生的边沿。
3. 确定所选地址来自当前项、下一核位置、下一行还是输入描述符。
4. 分别标记请求寄存器保存和缓存正式接收，核对两次接收条件。
5. 检查预读是否曾被选中，以及正式地址、组号和范围是否符合已保存的查询信息。
6. 检查缓存命中、缺失、资源冲突和响应队列容量。
7. 在成功响应周期检查 `wr_valid && wr_ready`，再检查下一请求能否在同一个上升沿保存。
8. 对错误、填充、跨字和换行分别检查状态选择，避免沿用普通连续读取条件。
