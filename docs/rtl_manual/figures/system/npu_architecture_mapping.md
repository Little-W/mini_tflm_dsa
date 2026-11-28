# NPU 总体架构图的模块对应关系

图中展示矩阵和向量计算、卷积读取以及共享存储的主要功能。方框按功能组织，部分方框表示一个模块内的功能区域。

| 图中名称 | 当前 RTL 对应模块或功能 |
| --- | --- |
| AXI-Lite Interface、REGS | `npu_axil_top` 的从接口和 `npu_axil_reg_if` |
| Ctrl & Config | `npu_axil_reg_if` 的配置寄存器和 `npu_task_configuration` 的任务配置处理 |
| NPU Controller | `npu_matrix_engine` 内的 `npu_controller` |
| IA Loader | `npu_matrix_engine` 内的 `ia_loader` |
| Weight Loader | `npu_matrix_engine` 内的 `kernel_loader` |
| Bias Loader | `npu_matrix_engine` 内的 `bias_loader` |
| WS Systolic Array、Partial Sum Buffer | `compute_core` 内的 `ws_systolic_array` 和 `ps_buffer` |
| Activation / Quantization | `npu_output_pipeline` 内的偏置处理和 `vec_requant` |
| Output FIFO | `npu_output_pipeline` 内的 `vec_s8_to_fifo` 和 `vec_s16_to_fifo` |
| OA Writer | `npu_output_pipeline` 内的 `oa_writer` |
| Block DMA | `npu_top` 内的 `axi_block_dma_arbiter` |
| Linear Read | `axi_dual_block_dma` 的线性读通路 |
| im2col、Window Cache | `axi_dual_block_dma` 内的 `conv_im2col_frontend`，其中包含 `conv_read_cache` 和 `conv_windowed_cache` |
| Vector Engine | `npu_top` 按配置生成的 `vector_engine` |
| Vector Shared Store | `npu_top` 内的 `vector_shared_store`，在共享存储启用时提供向量权重和部分和访问 |
| IA / PS Shared RAM | 按配置选择的 `ia_ps_channel_ram` 或 `ia_ps_shared_ram`；矩阵和向量任务分时访问 |
| AXI Master Interface | `npu_top` 的 AXI 主接口；读通路经过 `npu_operand_cache_bridge` |

图中的加载和写回连接表示对应数据通路；任务参数和数据流模式会影响实际执行。DMA 的卷积展开通路按配置启用，线性读取不经过该通路。`VECTOR_ENGINE_CAPABLE=1` 时生成向量引擎，`SHARED_RAM_ENABLED=1` 时生成向量共享存储访问模块和共享 RAM；这两个条件由构建配置及参数共同决定。向量任务配置和完成状态由 `npu_axil_top` 与 `npu_top` 交互。阵列网格用于表示并行计算结构，实际阵列尺寸由参数确定。矩阵引擎还支持 IS 数据流。

[共享存储连接图](npu_shared_storage.png)展示矩阵和向量任务如何通过端口选择访问共享 RAM；[Draw.io 图源](npu_shared_storage.drawio)可编辑。矩阵和向量任务互斥，`run_vector` 选择共享存储的访问方。
