# 量化与写回

本章描述 `rtl/npu/writeback` 下的量化、输出缓存和写回模块。所有时序以 `clk` 上升沿为准；`rst_n` 为低有效，具体寄存器的同步或异步复位方式以各模块源码为准。图中箭头表示数据流，配置、容量反馈和 DMA 授予信号见下文接口说明。

## 总体结构

![输出处理接口](figures/top/output-pipeline-ports.png)

可编辑图源：[output-pipeline-ports.drawio](figures/top/output-pipeline-ports.drawio)。`npu_output_pipeline` 中，累加结果经 `registered_vector_add` 加偏置后进入 `vec_requant`；量化输出根据 `i_run_16x8` 进入 S8 或 S16 缓存。所选缓存的数据、掩码和请求送给 `oa_writer`，后者通过共享 DMA 写回。深度卷积共享量化接口和量化参数 DMA 读取接口独立于这条写数据路径。双向箭头表示请求、数据和接收条件的不同方向。实际连接见 [npu_output_pipeline.sv](../../rtl/npu/top/npu_output_pipeline.sv)。

## 分册目录

- [重新量化](writeback/requant.md)：参数装载、量化通道及分组缓存。
- [S8 输出缓存](writeback/s8.md)：行缓存、转置与合并输出。
- [S16 输出缓存](writeback/s16.md)：十六位结果缓存与容量判断。
- [公共容量判断和行存储](writeback/common.md)：水位比较与行 RAM。
- [写回控制](writeback/writer.md)：DMA 写回描述符及数据握手。
