# 通道缓冲与 DMA 环形写缓冲

## SoC 双槽乒乓通道缓冲

`rtl/soc/bus_buffers/soc_axi_pingpong_chan.sv` 与 `rtl/soc/bus_buffers/soc_axi_pingpong_wrappers.sv` 为 SoC 顶层互连矩阵、处理器、NPU 与主存储器提供标准的双槽乒乓通道时序切片。

![通道缓冲结构](../figures/soc/pingpong-channel.png)

可编辑图源：[pingpong-channel.drawio](../figures/soc/pingpong-channel.drawio)。写槽由 `push` 与 `wr_sel_q` 决定；握手在时钟上升沿采样，状态在同一边沿更新。

`soc_axi_pingpong_chan` 为两个槽的 FIFO，端口为 `s_valid/s_ready/s_data` 与 `m_valid/m_ready/m_data`，在各自有效与就绪同时成立时接收或发送。缓冲为空时没有组合直通，接收后至少经过一个时钟周期输出有效；缓冲为满时 `s_ready = 0`，即使同一周期下游接收也不会同时接收上游数据；非空且未满时支持同周期并发接收与发送。该模块采用同步低有效复位，在 `XILINX_FPGA` 且通道宽度不少于 24 位时自然推断为分布式存储。

下图示例展示缓冲由空变满、满时下游接收、同时接收与发送以及下游暂停接收的握手过程。图中每列显示编号上升沿之后的状态，握手发生在下一上升沿；背压持续时间由下游决定。

![双槽缓冲握手时序](../figures/soc/timing/chan.png)

[WaveJSON 源文件](../figures/soc/timing/chan.json5) · [SVG](../figures/soc/timing/chan.svg) · [离线交互页面](../figures/soc/timing/chan.html)

| `soc_axi_pingpong_chan` 端口 | 方向 | 位宽 | 含义 |
| --- | --- | --- | --- |
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 同步低有效复位。 |
| `s_valid` | 输入 | 1 | 输入数据有效。 |
| `s_ready` | 输出 | 1 | 可以接收输入数据。 |
| `s_data` | 输入 | `WIDTH` | 待缓冲数据。 |
| `m_valid` | 输出 | 1 | 输出数据有效。 |
| `m_ready` | 输入 | 1 | 下游可以接收输出数据。 |
| `m_data` | 输出 | `WIDTH` | 已缓冲的输出数据。 |

| 封装模块 | 独立缓冲通道 | 在 `soc_top` 中的使用位置 |
| --- | --- | --- |
| `soc_axi_pingpong_buffer` | 正向 `AR/AW/W`，反向 `R/B` | 参数控制的 NPU 或主存储器完整 AXI4 通道缓冲。 |
| `soc_axi_read_pingpong_buffer` | 正向 `AR`，反向 `R` | 参数控制的处理器只读通道缓冲。 |
| `soc_axi_write_pingpong_buffer` | 正向 `AW/W`，反向 `B` | 参数控制的处理器或主存储器只写通道缓冲。 |
| `soc_axil_pingpong_buffer` | 正向 `AW/W/AR`，反向 `B/R` | NPU 寄存器配置接口与通用异步收发器外设接口。 |

每个列出的通道均拥有独立的两个槽位，地址属性、字节使能、突发末拍标志与响应字段均随各自通道成组保存。

## DMA 环形双槽写寄存器缓冲与扇出隔离

在 NPU 内部 DMA 写回通路上（`axi_linear_block_dma` -> `axi_write_page_guard` -> `npu_local_sram_router` -> 外部 AXI4 写通道），如果使用传统的头尾滑移寄存器切片，下游反压信号 `m_axi_wready` 必须直接驱动多达 146 位宽数据寄存器的时钟使能端（CE）以及尾槽到头槽的多路选择端，在 120 MHz Artix-7 FPGA 实现中容易引发高扇出拥塞与建立时间违例。

为此，仓库在 `rtl/npu/dma/block/axi_dual_block_dma.sv` 首部（与双模块 DMA 同文件归并）实现了专用环形 2 槽写寄存器缓冲 `dma_register_buffer`，并配合 `rtl/npu/dma/block/axi_linear_block_dma.sv` 中的 64 位分级字节左旋对齐网络 `g_write_rot_64b` 与 4 KiB 页边界拆分单元 `axi_write_page_guard` 共同完成写通道时序收敛。其内部结构及与 `soc_axi_pingpong_chan` 的差异如下图所示（可编辑源文件位于 `../figures/soc/dma_ring_write_buffer.drawio`）。

![环形双槽寄存器缓冲与下游反压扇出隔离结构](../figures/soc/dma_ring_write_buffer.png)

### `dma_register_buffer` 扇出隔离机理

`dma_register_buffer`（参数宽度 `p_width`）包含两个无复位数据槽寄存器 `slot0_data_q`、`slot1_data_q` 与四个异步低有效复位控制触发器（写指针 `wr_ptr_q`、读指针 `rd_ptr_q`、输出有效 `valid_q` 与输入就绪 `ready_q`）：

1. **输入数据直连双槽 D 端**：上游输入 `i_data` 直接送入 `slot0_data_q` 与 `slot1_data_q` 的数据输入端，不再设置传统滑移缓冲中从尾槽搬移至头槽的反馈多路选择器，降低组合级数。
2. **数据槽时钟使能与下游 `i_ready` 解耦**：令上游接收条件 `accept_input = i_valid && ready_q`，下游发送条件 `accept_output = valid_q && i_ready`。两槽的写入使能分别仅为 `accept_input && !wr_ptr_q` 与 `accept_input && wr_ptr_q`，完全不包含 `i_ready`（即 `m_axi_wready`）。下游反压 `i_ready` 仅驱动 3 个单比特控制触发器（`rd_ptr_q`、`valid_q`、`ready_q`），将 146 位宽写数据寄存器的时钟使能扇出与下游反压信号隔离。
3. **输出 2 选 1 指针读出**：输出端按 `o_data = rd_ptr_q ? slot1_data_q : slot0_data_q` 直接选出队头数据，`o_valid = valid_q`、`o_ready = ready_q`，在全速背靠背传输下保持每周期 1 拍吞吐（零气泡）。

| 对比维度 | `soc_axi_pingpong_chan` | `dma_register_buffer` |
| --- | --- | --- |
| 所在文件 | `rtl/soc/bus_buffers/soc_axi_pingpong_chan.sv` | `rtl/npu/dma/block/axi_dual_block_dma.sv` |
| 复位方式 | 同步低有效复位 | 4 个控制触发器异步低有效复位；双数据槽无复位 |
| 存储实现 | `XILINX_FPGA` 且 `WIDTH >= 24` 时推断为分布式存储 | 恒使用独立寄存器实现双槽环形队列 |
| 下游 `ready` 扇出范围 | 参与状态计数与读指针更新 | 仅驱动 3 个单比特控制触发器，与宽位数据槽使能完全隔离 |
| 典型应用位置 | SoC AXI4/AXI-Lite 总线矩阵切分 | NPU 写回 DMA 通道隔离 `m_axi_wready` 扇出 |

### `axi_linear_block_dma` 64 位写对齐与页边界保护

在 `rtl/npu/dma/block/axi_linear_block_dma.sv` 中，写通路进一步采用两项配套结构与 `dma_register_buffer` 协同工作：

1. **64 位分级字节左旋对齐网络（`g_write_rot_64b`）**：针对 64 位 AXI4 写总线，模块以 3 级移位选择器（按偏移字节的位 2、位 1、位 0 依次执行 4 字节、2 字节、1 字节旋转）替代旧版 128 位宽移位器与合并多路树，将非对齐写数据与 8 位字节写掩码直接旋转至目标总线拍位置，以减少组合逻辑面积与路径延迟。
2. **4 KiB 页边界拆分单元（`axi_write_page_guard`）**：所有出站写地址突发在进入下游总线前均经过 `axi_write_page_guard` 检查，一旦单次写突发跨越 4 KiB 地址边界（例如从 `0x0001_0FF0` 连续写入 32 字节），模块自动将其拆分为 `0x0001_0FF0`（16 字节，`awlen = 1`）与 `0x0001_1000`（16 字节，`awlen = 1`）两笔合法 AXI4 写突发，并在内部重组 `wlast` 与收集全部 `bresp` 响应。

## AXI 和 AXI-Lite 缓冲端口

四个 SoC 乒乓缓冲封装共有以下时钟与复位端口：

| 端口 | 方向 | 位宽 | 含义 |
| --- | --- | --- | --- |
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 同步低有效复位。 |

其余端口按下表选择，方向均相对于模块；`ADDR_WIDTH` 和 `DATA_WIDTH` 默认为 32。

| 通道 | 端口 | 方向 | 位宽 | 含义 |
| --- | --- | --- | --- | --- |
| AR | `s_axi_arvalid` | 输入 | 1 | 上游提供的读地址有效。 |
| AR | `s_axi_arready` | 输出 | 1 | 缓冲区可以接收上游读地址。 |
| AR | `s_axi_araddr` | 输入 | `ADDR_WIDTH` | 上游读地址。 |
| AR | `s_axi_arcache` | 输入 | 4 | 上游读事务缓存属性。 |
| AR | `s_axi_arprot` | 输入 | 3 | 上游读访问保护属性。 |
| AR | `s_axi_arlock` | 输入 | 2 | 上游读事务锁定属性。 |
| AR | `s_axi_arburst` | 输入 | 2 | 上游读突发地址模式。 |
| AR | `s_axi_arlen` | 输入 | 8 | 上游读突发拍数减一。 |
| AR | `s_axi_arsize` | 输入 | 3 | 上游每拍读取字节数的以二为底对数。 |
| AR | `m_axi_arvalid` | 输出 | 1 | 发往下游的读地址有效。 |
| AR | `m_axi_arready` | 输入 | 1 | 下游可以接收读地址。 |
| AR | `m_axi_araddr` | 输出 | `ADDR_WIDTH` | 发往下游的读地址。 |
| AR | `m_axi_arcache` | 输出 | 4 | 发往下游的读事务缓存属性。 |
| AR | `m_axi_arprot` | 输出 | 3 | 发往下游的读访问保护属性。 |
| AR | `m_axi_arlock` | 输出 | 2 | 发往下游的读事务锁定属性。 |
| AR | `m_axi_arburst` | 输出 | 2 | 发往下游的读突发地址模式。 |
| AR | `m_axi_arlen` | 输出 | 8 | 发往下游的读突发拍数减一。 |
| AR | `m_axi_arsize` | 输出 | 3 | 发往下游的每拍读取字节数的以二为底对数。 |
| R | `s_axi_rvalid` | 输出 | 1 | 发往上游的读响应有效。 |
| R | `s_axi_rready` | 输入 | 1 | 上游可以接收读响应。 |
| R | `s_axi_rdata` | 输出 | `DATA_WIDTH` | 返回上游的读取数据。 |
| R | `s_axi_rresp` | 输出 | 2 | 返回上游的读响应状态。 |
| R | `s_axi_rlast` | 输出 | 1 | 标记发往上游的读突发数据是最后一次传输。 |
| R | `m_axi_rvalid` | 输入 | 1 | 下游提供的读响应有效。 |
| R | `m_axi_rready` | 输出 | 1 | 缓冲区可以接收下游读响应。 |
| R | `m_axi_rdata` | 输入 | `DATA_WIDTH` | 下游返回的读取数据。 |
| R | `m_axi_rresp` | 输入 | 2 | 下游返回的读响应状态。 |
| R | `m_axi_rlast` | 输入 | 1 | 标记下游返回的读突发数据是最后一次传输。 |
| AW | `s_axi_awvalid` | 输入 | 1 | 上游提供的写地址有效。 |
| AW | `s_axi_awready` | 输出 | 1 | 缓冲区可以接收上游写地址。 |
| AW | `s_axi_awaddr` | 输入 | `ADDR_WIDTH` | 上游写地址。 |
| AW | `s_axi_awcache` | 输入 | 4 | 上游写事务缓存属性。 |
| AW | `s_axi_awprot` | 输入 | 3 | 上游写访问保护属性。 |
| AW | `s_axi_awlock` | 输入 | 2 | 上游写事务锁定属性。 |
| AW | `s_axi_awburst` | 输入 | 2 | 上游写突发地址模式。 |
| AW | `s_axi_awlen` | 输入 | 8 | 上游写突发拍数减一。 |
| AW | `s_axi_awsize` | 输入 | 3 | 上游每拍写入字节数的以二为底对数。 |
| AW | `m_axi_awvalid` | 输出 | 1 | 发往下游的写地址有效。 |
| AW | `m_axi_awready` | 输入 | 1 | 下游可以接收写地址。 |
| AW | `m_axi_awaddr` | 输出 | `ADDR_WIDTH` | 发往下游的写地址。 |
| AW | `m_axi_awcache` | 输出 | 4 | 发往下游的写事务缓存属性。 |
| AW | `m_axi_awprot` | 输出 | 3 | 发往下游的写访问保护属性。 |
| AW | `m_axi_awlock` | 输出 | 2 | 发往下游的写事务锁定属性。 |
| AW | `m_axi_awburst` | 输出 | 2 | 发往下游的写突发地址模式。 |
| AW | `m_axi_awlen` | 输出 | 8 | 发往下游的写突发拍数减一。 |
| AW | `m_axi_awsize` | 输出 | 3 | 发往下游的每拍写入字节数的以二为底对数。 |
| W | `s_axi_wvalid` | 输入 | 1 | 上游提供的写数据有效。 |
| W | `s_axi_wready` | 输出 | 1 | 缓冲区可以接收上游写数据。 |
| W | `s_axi_wdata` | 输入 | `DATA_WIDTH` | 上游写入数据。 |
| W | `s_axi_wstrb` | 输入 | `DATA_WIDTH/8` | 上游写入字节使能。 |
| W | `s_axi_wlast` | 输入 | 1 | 标记上游提供的写突发数据是最后一次传输。 |
| W | `m_axi_wvalid` | 输出 | 1 | 发往下游的写数据有效。 |
| W | `m_axi_wready` | 输入 | 1 | 下游可以接收写数据。 |
| W | `m_axi_wdata` | 输出 | `DATA_WIDTH` | 发往下游的写入数据。 |
| W | `m_axi_wstrb` | 输出 | `DATA_WIDTH/8` | 发往下游的写入字节使能。 |
| W | `m_axi_wlast` | 输出 | 1 | 标记发往下游的写突发数据是最后一次传输。 |
| B | `s_axi_bvalid` | 输出 | 1 | 发往上游的写响应有效。 |
| B | `s_axi_bready` | 输入 | 1 | 上游可以接收写响应。 |
| B | `s_axi_bresp` | 输出 | 2 | 返回上游的写响应状态。 |
| B | `m_axi_bvalid` | 输入 | 1 | 下游提供的写响应有效。 |
| B | `m_axi_bready` | 输出 | 1 | 缓冲区可以接收下游写响应。 |
| B | `m_axi_bresp` | 输入 | 2 | 下游返回的写响应状态。 |

| 模块 | 上表对应端口集合 |
| --- | --- |
| `soc_axi_pingpong_buffer` | AR、R、AW、W、B 的全部行。 |
| `soc_axi_read_pingpong_buffer` | AR、R 的全部行。 |
| `soc_axi_write_pingpong_buffer` | AW、W、B 的全部行。 |
| `soc_axil_pingpong_buffer` | 使用下表列出的 AXI-Lite 端口。 |

`soc_axil_pingpong_buffer` 的完整 AXI-Lite 端口如下：

| 端口 | 方向 | 位宽 | 含义 |
| --- | --- | --- | --- |
| `s_axil_awaddr` | 输入 | `ADDR_WIDTH` | 上游写地址。 |
| `s_axil_awprot` | 输入 | 3 | 上游写访问保护属性。 |
| `s_axil_awvalid` | 输入 | 1 | 上游提供的写地址有效。 |
| `s_axil_awready` | 输出 | 1 | 缓冲区可以接收上游写地址。 |
| `s_axil_wdata` | 输入 | `DATA_WIDTH` | 上游写入数据。 |
| `s_axil_wstrb` | 输入 | `DATA_WIDTH/8` | 上游写入字节使能。 |
| `s_axil_wvalid` | 输入 | 1 | 上游提供的写数据有效。 |
| `s_axil_wready` | 输出 | 1 | 缓冲区可以接收上游写数据。 |
| `s_axil_bresp` | 输出 | 2 | 返回上游的写响应状态。 |
| `s_axil_bvalid` | 输出 | 1 | 发往上游的写响应有效。 |
| `s_axil_bready` | 输入 | 1 | 上游可以接收写响应。 |
| `s_axil_araddr` | 输入 | `ADDR_WIDTH` | 上游读地址。 |
| `s_axil_arprot` | 输入 | 3 | 上游读访问保护属性。 |
| `s_axil_arvalid` | 输入 | 1 | 上游提供的读地址有效。 |
| `s_axil_arready` | 输出 | 1 | 缓冲区可以接收上游读地址。 |
| `s_axil_rdata` | 输出 | `DATA_WIDTH` | 返回上游的读取数据。 |
| `s_axil_rresp` | 输出 | 2 | 返回上游的读响应状态。 |
| `s_axil_rvalid` | 输出 | 1 | 发往上游的读响应有效。 |
| `s_axil_rready` | 输入 | 1 | 上游可以接收读响应。 |
| `m_axil_awaddr` | 输出 | `ADDR_WIDTH` | 发往下游的写地址。 |
| `m_axil_awprot` | 输出 | 3 | 发往下游的写访问保护属性。 |
| `m_axil_awvalid` | 输出 | 1 | 发往下游的写地址有效。 |
| `m_axil_awready` | 输入 | 1 | 下游可以接收写地址。 |
| `m_axil_wdata` | 输出 | `DATA_WIDTH` | 发往下游的写入数据。 |
| `m_axil_wstrb` | 输出 | `DATA_WIDTH/8` | 发往下游的写入字节使能。 |
| `m_axil_wvalid` | 输出 | 1 | 发往下游的写数据有效。 |
| `m_axil_wready` | 输入 | 1 | 下游可以接收写数据。 |
| `m_axil_bresp` | 输入 | 2 | 下游返回的写响应状态。 |
| `m_axil_bvalid` | 输入 | 1 | 下游提供的写响应有效。 |
| `m_axil_bready` | 输出 | 1 | 缓冲区可以接收下游写响应。 |
| `m_axil_araddr` | 输出 | `ADDR_WIDTH` | 发往下游的读地址。 |
| `m_axil_arprot` | 输出 | 3 | 发往下游的读访问保护属性。 |
| `m_axil_arvalid` | 输出 | 1 | 发往下游的读地址有效。 |
| `m_axil_arready` | 输入 | 1 | 下游可以接收读地址。 |
| `m_axil_rdata` | 输入 | `DATA_WIDTH` | 下游返回的读取数据。 |
| `m_axil_rresp` | 输入 | 2 | 下游返回的读响应状态。 |
| `m_axil_rvalid` | 输入 | 1 | 下游提供的读响应有效。 |
| `m_axil_rready` | 输出 | 1 | 缓冲区可以接收下游读响应。 |
