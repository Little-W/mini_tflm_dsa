# im2col 流式处理

本册介绍 `rtl/npu/conv/im2col/stream` 的模块层次、接口、组合逻辑及流式传输行为。各章节列出逐信号接口，并通过原生 Draw.io 图源和渲染图说明实例关系。

## 章节索引

| 章节 | 内容 |
|---|---|
| [流式传输和缓存访问](conv-stream/stream.md) | `conv_im2col_stream` 参数、接口、直接实例和传输行为 |
| [分块与地址辅助模块](conv-stream/auxiliary.md) | 配置、通道上下文、范围和地址选择 |
| [运行状态选择](conv-stream/control.md) | 流式状态及行、卷积核位置和列推进 |
| [读取请求](conv-stream/request.md) | 描述符、当前字和推进读取请求 |
| [样本格式化](conv-stream/formatter.md) | 样本选择、偏移和格式转换 |
| [通道组范围](conv-stream/group-ranges.md) | 通道组范围及比较模块 |
| [分块低位范围](conv-stream/tile-group-low.md) | 分段减法和范围检查 |
| [请求上下文及组选择](conv-stream/request-context.md) | 连续读取、下一行读取和组范围选择 |
| [传输末列](conv-stream/chunk-end.md) | 分块末列判断 |
| [格式化选择与加法](conv-stream/formatter-mux.md) | 候选数据选择、归并与样本加法 |
| [字与组推进](conv-stream/progress.md) | 数据字边界、命中及通道组推进 |
| [数据字范围和命中](conv-stream/word-range-hit.md) | 字节覆盖、数据字复用与固定步长匹配 |

接口宽度表达式采用各模块的参数名称。时序示例及其条件位于[流式传输和缓存访问](conv-stream/stream.md)章节。
