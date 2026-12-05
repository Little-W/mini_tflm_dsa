# NPU 功能域索引

本目录按 `rtl/npu` 的功能域组织，涵盖顶层、控制、数据搬运、计算和存储。各分册包含对应模块的接口与设计说明，并提供细分文档入口。系统连接及软件寄存器见[手册总索引](README.md)和 [AXI 接口分册](axi_top.md)。

NPU 表示神经网络处理器。文中的 IA 表示输入激活数据，OA 表示输出数据，PS 表示部分和，PE 表示执行乘加等运算的处理单元。WS 表示权重驻留数据流，即计算时在阵列中保留权重；IS 表示输入驻留数据流，即计算时在阵列中保留输入。DMA 表示直接存储器访问，用于搬运数据；AXI 是片上总线接口，AXI-Lite 是用于寄存器访问的简化接口。SRAM 表示静态随机存储器，Bank 表示可以单独选择的存储体。

![NPU 内部架构](figures/system/npu_architecture.png)

[可编辑架构图](figures/system/npu_architecture.drawio)

| RTL 功能域 | 分册 | 内容 |
| --- | --- | --- |
| `top` | [NPU 顶层](top.md) | 顶层连接、矩阵执行与辅助模块 |
| `control` | [控制模块](control.md) | 矩阵任务控制与部分和帧调度 |
| `dma` | [DMA](dma.md)、[DMA 缓存](dma-cache.md) | 块传输、仲裁、窗口队列和卷积读取缓存 |
| `conv` | [卷积前端](conv.md)、[卷积数据流](conv-stream.md)、[卷积请求](conv-request.md)、[向量处理](conv-vector.md) | 卷积输入展开、读取与向量引擎 |
| `loaders` | [数据加载器](loaders.md) | 输入、权重和偏置加载 |
| `compute` | [计算模块](compute.md) | 计算阵列与相关模块 |
| `buffers` | [缓冲模块](buffers.md) | 缓冲和共享存储 |
| `ps_compact` | [部分和帧存储](ps_compact.md) | 部分和帧存储与自适应编码 |
| `writeback` | [量化与写回](writeback.md) | 量化、输出缓存和写回 |
