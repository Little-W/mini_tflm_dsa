# 缓存返回的寄存边界

多项请求队列按正式请求的接收顺序返回数据。返回有效位来自已保存的同步读取资格或响应队列计数，当前输入地址和标签比较在时钟边沿之前完成。

正式输入具有完整命中资格且前面没有未处理结果时，缓存同步数据 RAM 的读出寄存器承担响应的第一级。请求在同一边沿进入请求队列，命中有效位和路号随数据保存。下一周期处理该请求的元数据并返回数据；返回受阻时，将数据和错误状态写入现有响应队列。两个队列的容量保持原有参数定义，连续请求支持同时消费与重新装载。

预读输入在正式接收前准备同步读取内容。正式请求匹配已经准备的完整地址、组号和快照时，命中数据在正式接收边沿写入响应队列。两种返回来源共用顺序检查，正式请求的元数据在其处理边沿更新。

## 验证入口

```sh
python3 test/cache_read_result/check_protocol.py --mode fpga --out build/cache_read_result/protocol
python3 test/cache_read_result/check_capture.py --out build/cache_read_result/capture
python3 test/cache_read_result/check_metadata.py --out build/cache_read_result/metadata
python3 test/cache_response_ready/check_return.py --out build/cache_read_result/return
python3 test/cache_pipeline/run_queued_preview.py --mode fpga --cache-sets 16 --depth 2 --read-width 64 --jobs 1 --out build/cache_read_result/cache
```

状态证明使用真实缓存模块与复位过程，检查预读身份、正式接收、同步结果的请求归属、处理资格、队列转存和返回状态。捕获资格、异步标签读取及返回选择另外比较完整位向量；所有输入位均覆盖 `0`、`1`、`X`、`Z`。

协议测试包含 27 项场景，覆盖连续命中、每周期接收与返回、随机反压、同步读出受阻后的转存、取消、重新配置、地址及组号不匹配、越界和填充冲突。综合分析继续采用完整前端或窗口 DMA 连接：

```sh
python3 test/cache_response_ready/measure.py --out build/cache_read_result/mapping
python3 test/cache_response_ready/measure.py --dma --out build/cache_read_result/dma_mapping
```

当前实现与验证结果见 [同步 RAM 读取结果](../cache_read_result/README.md)。
