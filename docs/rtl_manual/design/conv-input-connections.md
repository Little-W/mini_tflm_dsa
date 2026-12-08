# 缓存、im2col 与卷积计算单元怎样连接

[设计解读索引](README.md) · [卷积取数概览](conv-overview.md) · [位置和缓存字段](window-cache-reuse.md)

## 1. 先看各部分保存什么、负责什么

卷积前端 `conv_im2col_frontend` 按输出位置和卷积核位置计算输入地址。它内部的 `conv_read_cache` 保存原始输入字节，内部实现为 `conv_windowed_cache`。前端从返回的数据字中选择输入元素，完成补零、INT8 输入偏移校正或 INT16 样本选择，然后输出 16 位样本。

普通矩阵卷积使用这些样本填入输入存储。`ia_loader` 管理各块的写入和读取，将一行计算需要的数据形成 `ia_out`，送往 `compute_core`。计算单元采用 `ia_vec_in` 作为输入，并用 `ia_row_valid` 标记本周期的输入行有效。

这里有两处用途不同的存储：窗口缓存保存按地址分行的原始输入字节；矩阵输入存储保存按展开矩阵顺序整理的样本，读取时形成 16 位计算输入，紧凑存储配置可使用压缩表示。图像坐标、展开矩阵行列和硬件阵列行列的定义见[位置说明](window-cache-reuse.md)。

## 2. 前端怎样请求缓存，缓存怎样返回数据

![前端内部缓存请求、返回及DMA输出寄存器连接](../figures/design/conv-cache-interfaces.png)

[Draw.io](../figures/design/conv-cache-interfaces.drawio) · [SVG](../figures/design/conv-cache-interfaces.svg)

图中箭头标出请求或数据的传递方向。每组 `ready` 信号由接收方反向提供，具体连接如下。

| 接口 | 谁发起，谁接收 | 接收条件与内容 |
| --- | --- | --- |
| 分块描述 `tile_*` | DMA 向前端发送；前端返回 `tile_ready`。 | `tile_valid && tile_ready` 时接收 `tile_p0/q0/rows/cols/slot/group/narrow`，确定要准备哪一块输入。 |
| 缓存请求 `req_*` | 前端向内部缓存发送；缓存返回 `req_ready`。 | 前端的 `cache_port_valid` 连接 `req_valid`，`cache_port_ready` 接收 `req_ready`。握手时接收字节地址、索引、通道分段和行号信息。 |
| 缓存响应 `rsp_*` | 缓存向前端返回；前端提供 `rsp_ready`。 | `cache_rsp_valid && cache_rsp_ready` 时接收返回数据或错误。所需数据未准备好时，前端保留请求并等待。 |
| 外部地址通道 AR | 缓存的范围读取器发出地址，系统存储接口提供 `arready`。 | `arvalid && arready` 接收 `araddr/arlen/arsize/arburst`。 |
| 外部数据通道 R | 系统存储接口返回数据，读取器提供 `rready`。 | `rvalid && rready` 接收 `rdata/rresp/rlast`。返回字节被写入缓存，读取错误随本次填充保存。 |
| 前端输出 `wr_*` | 前端向 DMA 输出寄存器发送，寄存器控制逻辑返回 `wr_ready`。 | `wr_valid && wr_ready` 时同时保存样本、掩码、存储槽、块内行列和 `wr_last`。 |

前端也会先检查自己是否已经保存包含目标元素的数据字。能够复用时，直接选择其中的样本。输入坐标落在补零区域时，前端直接形成零值。需要新的数据字时，才向内部缓存发出正式请求；缓存未命中时，再经 DMA 的读取通道仲裁向系统存储器发起读取。

当前顶层采用 128 位缓存读取块，一份成功响应可包含 16 个 INT8 通道。顶层为矩阵配置 16 条数据通道，输入激活宽通道使能通过仲裁器传给 DMA，决定本拍是否使用完整输出宽度；窄输出仍可保存并继续使用同一宽缓存字。地址排列、宽通道选择与分拍示例见[NHWC 多通道请求与命中](nhwc-read-path.md)。

逐个动作、判断及等待分支见[前端取数流程](../conv/conv_im2col_frontend.md)和[缓存请求处理流程](../dma-cache/windowed-dataflow.md)。

## 3. 展开数据怎样进入矩阵计算

![DMA、输入加载器、共享输入存储和计算单元的连接](../figures/design/conv-input-storage.png)

[Draw.io](../figures/design/conv-input-storage.drawio) · [SVG](../figures/design/conv-input-storage.svg)

此图展示启用顶层共享输入存储时的连接。`ia_loader` 负责安排输入块的存放位置和发送顺序；顶层共享存储按配置使用 `ia_ps_channel_ram` 或 `ia_ps_shared_ram`。

| 连接 | 实际信号 | 发生的操作 |
| --- | --- | --- |
| 输入加载器申请读取 | `ia_req`、`ia_granted`、`ia_start` 及 `ia_p0/q0/group/slot_id` 等描述字段 | 输入读取经过 `axi_block_dma_arbiter` 选择，再交给 `axi_dual_block_dma` 的 im2col 前端。 |
| DMA 返回展开元素 | `ia_wr_slot/row/col_base/data/valid/use_16bits` | 加载器按目标槽、行列及逐通道有效位接收元素。这里使用每个通道的 `valid`，接口没有另一个矩阵写入 `ready` 信号。 |
| 加载器写共享输入存储 | `ram_port_wr_en/addr/data/mask` | `ia_loader.u_cache_mgr` 将展开后的样本写入指定位置。 |
| 加载器读取输入行 | `ram_port_rd_en/addr`，返回 `ram_port_rd_data` | 按计算所需顺序发出地址，并按存储读取时序取回数据。 |
| 加载器向计算单元提供数据 | `ia_out → ia_vec_in`、`ia_row_valid` | 形成并行输入向量，并将输入行有效标记送入 `compute_core`。 |

样本通过输入存储与计算阶段衔接。输入加载器可以保留仍可复用的输入块，并继续准备后续块；写入、读取和计算的具体推进条件由加载器及矩阵控制决定。

计算还使用独立准备的权重。`weight_out` 连接计算单元的 `weight_in`，`store_weight_req` 和 `weight_commit` 控制权重装载与提交。

权重驻留模式下，`p_frame_exec_enabled=0` 时偏置送到计算核心，`p_frame_exec_enabled=1` 时由输出处理单元相加；输入驻留模式使用行偏置标量。跨分块累加使用部分和存储中保存的结果。计算结果通过 `acc_data_out` 与 `acc_data_valid` 交给后续结果处理。

## 4. 独立窗口请求怎样返回向量单元

向量任务使用 `win_req_*` 提出窗口读取。`conv_window_queue` 保存请求的 `p0/q0/cols/tag`，再向同一个 im2col 前端发送描述符。返回数据来自前端输出寄存器，随 `win_rsp_tag/col/mask` 交给向量引擎的输入槽。

- `win_req_valid && win_req_ready`：接收一个窗口请求。
- `frontend_valid && frontend_ready`：窗口队列向前端交付描述符。
- `win_rsp_valid && win_rsp_ready`：向量请求方接收一组返回样本。
- 同时 `win_rsp_last=1`：这一项窗口请求的返回结束。

这条通路直接返回向量输入槽；矩阵路径则按上一节写入输入存储，再由加载器读取。窗口描述队列保存请求字段和返回标签，样本数据由前端及其缓存读取过程产生。

描述符交付、样本接收、输入槽更新和错误处理的逐步分支见[向量窗口请求与返回流程](../conv-vector/address.md)。

## 5. 哪些条件会暂停，何时算完成

DMA 在前端输出之后保存一组完整数据：

```text
fe_output_ready = !fe_output_window || win_frontend_rsp_ready
fe_input_ready  = !fe_output_valid || fe_output_ready
```

`fe_input_ready` 连接前端的 `wr_ready`。寄存器为空，或者当前内容能够交付时，就能保存下一组样本。向量接收方暂停时，已保存的样本及其位置、掩码和最后一次传输标记一起保持。

| 完成信息 | 表示什么 |
| --- | --- |
| `tile_done` | 前端已经完成当前展开分块的输出；正常最后一次传输由 `wr_valid && wr_ready && wr_last` 确认。 |
| `rd_done` | 普通 DMA 块读取结束；图像命令还要等待前端结束并且输出寄存器中的内容能够交付。 |
| `ia_done` | 仲裁器给输入加载器的成功读取通知；发生卷积输入错误时，不产生成功通知。 |
| `win_rsp_last` | 标记一个独立窗口的最后一组返回样本，需与该组响应的接收条件一起使用。 |
| `tile_calc_over` | 计算单元完成矩阵块的计算结果处理。 |

外部读取、展开分块输出和矩阵计算各自有完成条件。前端输出结束后，后台预取或尚未返回的 AXI 事务还可能使读取忙状态保持有效。

## 6. 源码入口

- [顶层连接](../../../rtl/npu/top/npu_top.sv)。
- [矩阵引擎与加载器连接](../../../rtl/npu/top/npu_matrix_engine.sv)。
- [DMA 仲裁器](../../../rtl/npu/dma/block/axi_block_dma_arbiter.sv)与[双模式 DMA](../../../rtl/npu/dma/block/axi_dual_block_dma.sv)。
- [im2col 前端](../../../rtl/npu/conv/im2col/conv_im2col_frontend.sv)、[缓存封装](../../../rtl/npu/dma/cache/conv_read_cache.sv)与[缓存实现](../../../rtl/npu/dma/cache/conv_windowed_cache.sv)。
- [输入加载器](../../../rtl/npu/loaders/ia/ia_loader.sv)、[计算单元](../../../rtl/npu/compute/compute_core.sv)。
