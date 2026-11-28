# 多项请求缓存的连续预读

`p_preview_request=1` 时，缓存在正式请求前同步读取标签和数据。完整字节地址、缓存组号及查询快照匹配后，正式请求使用已经准备的内容；其他请求按接收顺序进入请求队列。每次正式握手保存请求的代次、释放序号、进度和几何事件字段。

当前请求具备处理条件时，读取端同时准备下一项预读内容。正式输入与预读输入分别计算读写冲突、有效位和元数据转发。哈希组号与窗口索引分别匹配保存快照，窗口模式只参与最终匹配选择。

返回有效位来自保存的同步读取结果或响应队列。正式输入可以在其接收边沿同时保存同步 RAM 数据和完整命中资格；预读匹配结果在正式接收边沿进入响应队列。返回受阻时，同步读出结果转存到原有响应队列。队列支持同周期出队和入队，连续命中流每个周期接收一项请求并返回一项结果。

## 正确性检查

```sh
python3 test/cache_queued_preview/check_properties.py --out build/cache_queued_preview/properties
python3 test/cache_read_result/check_capture.py --out build/cache_queued_preview/capture
python3 test/cache_read_result/check_metadata.py --out build/cache_queued_preview/metadata
python3 test/cache_response_ready/check_return.py --out build/cache_queued_preview/return
```

状态证明从实际复位开始，覆盖预读身份、正式接收、请求保存、同步读取结果和响应队列之间的十六项关系。独立组合与存储检查逐位比较完整数据、有效信号、错误信号和保存事件，并覆盖四态输入。关闭预读以及单项队列的兼容性，可通过 `check_parent.py` 指定参考提交进行完整缓存逐周期比较。

## 协议与数值检查

```sh
python3 test/cache_pipeline/run_queued_preview.py --out build/cache_queued_preview/fpga --depth 2 --read-width 64 --mode fpga --cache-sets 16
python3 test/cache_pipeline/run_queued_preview.py --out build/cache_queued_preview/depth4 --depth 4 --read-width 128 --mode generic --cache-sets 16
```

每组协议测试包含 27 项场景：连续预读、持续每周期接收与返回、随机反压、稳定响应保持、取消、配置切换、地址及组号不匹配、越界、填充冲突和串行模式。实际配置、完整前端数值及性能结果见 [同步 RAM 读取结果](../cache_read_result/README.md)。

组号匹配与快照资格见 [并行组号匹配](parallel_set_match.md) 和 [查询组号的并行比较](lookup_set_match.md)。
