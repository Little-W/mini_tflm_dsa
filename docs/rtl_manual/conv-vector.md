# 向量处理模块

向量引擎连接任务控制、地址计算、操作数存储、计算单元和结果写回，支持向量归约、逐元素乘法、量化加法、深度卷积、池化及 Softmax。各模块的接口、时序和插图按功能分册说明。

![向量引擎的直接实例与主要数据连接](figures/conv-vector/engine-instances.png)

图中列出 `vector_engine` 的直接实例及部分数据连接。可编辑图源：[engine-instances.drawio](figures/conv-vector/engine-instances.drawio)。

| 分册 | 内容 |
|---|---|
| [向量引擎](conv-vector/engine.md) | 顶层配置、接口和任务握手。 |
| [任务控制](conv-vector/control.md) | 控制器、错误选择和核位置更新。 |
| [地址与窗口](conv-vector/address.md) | 地址生成、窗口请求、范围和计数辅助模块。 |
| [操作数存储](conv-vector/operand.md) | 输入、权重、量化参数和累加值存储。 |
| [配置与计算](conv-vector/compute.md) | 配置检查、处理单元、归约、乘法、舍入和激活。 |
| [Softmax](conv-vector/softmax.md) | 指数查表、累计和归一化。 |
| [结果写回](conv-vector/writeback.md) | 结果合并与 DMA 写入。 |
