# NPU 总体架构图的模块对应关系

图中展示矩阵和向量计算、卷积读取以及共享存储的主要功能。方框按功能组织，部分方框表示一个模块内的功能区域。

图中 IA 表示输入激活数据，OA 表示输出数据，PS 表示部分和；WS 表示权重驻留数据流，IS 表示输入驻留数据流。SRAM 表示静态随机存储器，Bank 表示可单独选择的存储体，FIFO 表示先进先出缓冲区。REGS 表示寄存器，Ctrl & Config 表示控制与配置；DMA 表示直接存储器访问模块，负责搬运数据。

| 图中名称 | 当前 RTL 对应模块或功能 |
| --- | --- |
| AXI-Lite Interface、REGS | `npu_axil_top` 的从接口和 `npu_axil_reg_if` |
| Ctrl & Config | `npu_axil_reg_if` 的配置寄存器和 `npu_task_configuration` 的任务配置处理 |
| NPU Controller | `npu_matrix_engine` 内的 `npu_controller` |
| IA Loader | `npu_matrix_engine` 内的 `ia_loader` |
| Weight Loader | `npu_matrix_engine` 内的 `kernel_loader` |
| Bias Loader | `npu_matrix_engine` 内的 `bias_loader` |
| WS Systolic Array | `compute_core` 内的 `ws_systolic_array` |
| Activation / Quantization | `npu_output_pipeline` 内的偏置处理和 `vec_requant` |
| Output FIFO | `npu_output_pipeline` 内的 `vec_s8_to_fifo` 和 `vec_s16_to_fifo` |
| OA Writer | `npu_output_pipeline` 内的 `oa_writer` |
| Block DMA | `npu_top` 内的 `axi_block_dma_arbiter` |
| Linear Read | `axi_dual_block_dma` 的线性读通路 |
| im2col、Window Cache | `axi_dual_block_dma` 内的 `conv_im2col_frontend`，其中包含 `conv_read_cache` 和 `conv_windowed_cache` |
| Vector Engine | `npu_top` 内的 `vector_engine` |
| Vector Shared Store | `npu_top` 内的 `vector_shared_store`，提供向量权重和部分和访问 |
| IA / PS Shared SRAM | `npu_top` 内的 `ia_ps_channel_ram` 或 `ia_ps_shared_ram` 及其物理 Bank；矩阵和向量任务分时访问同一组存储体 |
| AXI Master Interface | `npu_top` 的 AXI 主接口；读通路经过 `npu_operand_cache_bridge` |

图中的加载和写回连接表示对应数据通路；任务参数和数据流模式会影响实际执行。DMA 的卷积展开通路按配置启用，线性读取不经过该通路。`compute_core` 内的 `ps_buffer` 负责部分和访问控制；总体图中的共享 SRAM 表示 `npu_top` 的物理存储资源。共享 SRAM 的每个 Bank 数据宽度为 128 位，提供两路 IA 和四路 PS 访问接口；任务配置动态分配 IA Bank，其余 Bank 用于 PS。`config/npu_fpga.mk` 默认配置 7 个 Bank、每个 8192 字节，`config/npu.mk` 默认配置 9 个 Bank、每个 2048 字节。向量任务配置和完成状态由 `npu_axil_top` 与 `npu_top` 交互。阵列网格用于表示并行计算结构，实际阵列尺寸由参数确定。矩阵引擎还支持 IS 数据流。

在 WS 模式下，`p_frame_exec_enabled=0` 且偏置基地址非零时，保存的偏置送入计算核心；`p_frame_exec_enabled=1` 时，保存的偏置由输出处理模块与累加结果相加。IS 模式下，输出处理模块使用相应行的偏置标量。

[共享存储连接图](shared-storage-ports.png)展示向量任务配置，以及矩阵和向量任务如何通过端口选择访问共享 RAM；[Draw.io 图源](shared-storage-ports.drawio)可编辑。矩阵和向量任务互斥，`run_vector` 选择共享存储的访问方。
