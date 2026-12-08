# 缓冲与共享存储 RTL

本部分覆盖 `rtl/npu/buffers` 下的 13 个 SystemVerilog 模块。IA 表示输入数据，PS 表示部分和；地址单位和访问时序见各模块说明。

| 模块 | 说明 |
|---|---|
| [`ps_buffer`](buffers/ps-buffer.md) | 部分和行的保存与回放 |
| [`ps_buffer_wide_fifo`](buffers/ps-buffer.md#ps_buffer_wide_fifo) | 帧长度记录及顺序回放 |
| [`ps_buffer_exact_ram`](buffers/ps-buffer.md#ps_buffer_exact_ram) | 同步单写单读存储包装 |
| [`ia_ps_channel_ram`](buffers/ia-ps-channel-ram.md) | 固定 PS 通道与 IA 共享存储 |
| [`ia_ps_shared_ram`](buffers/ia-ps-shared-ram.md) | 物理块分配与共享存储仲裁 |
| [`vector_shared_store`](buffers/vector-shared-store.md) | 向量权重及部分和存储端口适配 |
| [`ia_channel_segment_enable`](buffers/shared-ram-helpers.md#ia_channel_segment_enable) | IA 分段访问选择 |
| [`ia_ps_role_ram`](buffers/shared-ram-helpers.md#ia_ps_role_ram) | 双地址共享存储段 |
| [`ps_channel_read_enable`](buffers/shared-ram-helpers.md#ps_channel_read_enable) | PS 通道读使能 |
| [`ps_channel_write_enable`](buffers/shared-ram-helpers.md#ps_channel_write_enable) | 判断部分和通道是否允许写入 |
| [`ps_channel_request_fault`](buffers/shared-ram-helpers.md#ps_channel_request_fault) | PS 请求故障判断 |
| [`shared_ram_capacity_next`](buffers/shared-ram-helpers.md#shared_ram_capacity_next) | 存储故障状态计算 |
| [`shared_ram_read_mux`](buffers/shared-ram-helpers.md#shared_ram_read_mux) | 存储读数据选择 |

各页面包含对应模块的参数、逐端口表、功能说明与相关插图（部分小型组合/存储辅助子模块已按所属功能域合并至同一文档，可通过锚点直接跳转）。端口表保留源代码中的打包维度与非打包数组维度；其中 `1` 表示标量，输入端口声明的默认值均列于含义说明中。

[缓冲与共享存储目录说明](buffers/reference.md)介绍文件分类和图中双向箭头的含义。
