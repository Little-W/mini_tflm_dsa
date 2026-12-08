# DMA 卷积读取缓存

本章说明 `rtl/npu/dma/cache` 中的卷积读取缓存。地址以字节为单位；`valid` 与 `ready` 同时为 1 的时钟上升沿完成一次传输。控制状态中的 `rst_n` 为低有效复位，存储器数据的可见性由有效状态限定。

## 层次关系

`conv_read_cache` 固定实例化 `conv_windowed_cache`。窗口实现包含 `conv_cache_request_path`、每路一个 `conv_cache_metadata_way` 和 `conv_sdp_ram`，以及目录外的 `conv_axi_span_reader`、预取检查和填充选择等辅助模块。其中，请求路径包含查询、队列、响应与快照辅助模块，各路通过 `conv_cache_rank_table` 记录替换优先级依据；`conv_next_use_predictor` 则作为独立的几何预测模块存在。

## 分册索引

| 分册 | 内容 |
|---|---|
| [缓存顶层和存储](dma-cache/top.md) | 缓存封装、窗口缓存、数据存储及下一次使用预测。 |
| [窗口缓存数据流](dma-cache/windowed-dataflow.md) | 缓存组织与队列实例、请求与查询、替换选择及填充提交。 |
| [请求与响应](dma-cache/request.md) | 请求通路、查询、队列、响应及快照模块。 |
| [缓存标签与状态](dma-cache/metadata.md) | 各路有效位、完整地址标签、通道分段编号及覆盖位置的选择。 |
| [预取](dma-cache/prefetch.md) | 预取地址、候选去重、检查是否允许预取以及队列优先级。 |
| [填充选择](dma-cache/launch.md) | 需求和预取填充选择、替换快照保持。 |
