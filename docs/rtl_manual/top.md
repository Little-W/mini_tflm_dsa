# NPU 顶层与矩阵执行模块

本分册依据 `rtl/npu/top` 的 SystemVerilog 实现，说明任务接收、矩阵执行、输出处理和辅助模块。端口宽度以各模块参数为准。矩阵输出为 `k × m`，累加维度长度为 `n`；地址及步长以字节为单位。

## 模块索引

| 文档 | 内容 |
| --- | --- |
| [NPU 顶层](top/npu_top.md) | `npu_top` |
| [矩阵执行](top/matrix_engine.md) | `npu_matrix_engine` |
| [输出处理](top/output_pipeline.md) | `npu_output_pipeline` |
| [任务配置](top/task_configuration.md) | `npu_task_configuration` |
| [操作数缓存桥](top/operand_cache_bridge.md) | `npu_operand_cache_bridge` |
| [帧地址准备](top/frame_address_prepare.md) | `frame_address_prepare` |
| [任务接收与帧控制辅助模块](top/control_helpers.md) | `npu_task_accept_qualify`、`npu_frame_row_tiles`、`npu_packed_extent`、`npu_frame_complete_select` |
| [偏置控制辅助模块](top/bias_helpers.md) | `npu_bias_address_zero`、`npu_bias_channel_match`、`npu_bias_execution_address`、`npu_bias_issue_optional`、`npu_bias_issue_reduce`、`npu_bias_issue_select`、`npu_bias_presence` |
| [输出偏置辅助模块](top/output_bias_helpers.md) | `npu_output_bias_advance`、`npu_output_bias_mask`、`npu_output_bias_row_select` |

![NPU 顶层架构](figures/system/npu_architecture.png)

[编辑顶层架构图](figures/system/npu_architecture.drawio)

相关模块见 [数据加载器](loaders.md)、[DMA 与缓存](dma.md) 和 [计算模块](compute.md)。
