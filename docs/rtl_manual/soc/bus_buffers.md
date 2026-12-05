# 通道缓冲

![通道缓冲结构](../figures/soc/pingpong-channel.png)

[可编辑的通道缓冲结构图](../figures/soc/pingpong-channel.drawio)。写槽由 `push` 和 `wr_sel_q` 决定；握手在时钟上升沿采样，状态在同一边沿更新。

`soc_axi_pingpong_chan` 为两个槽的 FIFO，端口为 `s_valid/s_ready/s_data` 与 `m_valid/m_ready/m_data`，在各自有效和就绪同时成立时接收或发送。空时没有组合直通，接收后至少一个时钟周期输出有效；满时 `s_ready=0`，即使同周期发送也不会接收。非空且未满时可同时接收与发送。复位为同步低有效；在 `XILINX_FPGA` 且通道宽度至少 24 时采用分布式存储。

下图示例展示缓冲由空变满、满时下游接收、同时接收与发送以及下游暂停接收。图中每列显示编号上升沿之后的状态，握手发生在下一上升沿；背压持续时间由下游决定。

![双槽缓冲握手时序](../figures/soc/timing/chan.png)

[WaveJSON 源文件](../figures/soc/timing/chan.json5) · [SVG](../figures/soc/timing/chan.svg) · [离线交互页面](../figures/soc/timing/chan.html)

| `soc_axi_pingpong_chan` 端口 | 方向 | 位宽 | 含义 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 同步低有效复位。 |
| `s_valid` | 输入 | 1 | 输入数据有效。 |
| `s_ready` | 输出 | 1 | 可接收输入数据。 |
| `s_data` | 输入 | `WIDTH` | 待缓冲数据。 |
| `m_valid` | 输出 | 1 | 输出数据有效。 |
| `m_ready` | 输入 | 1 | 下游可接收输出数据。 |
| `m_data` | 输出 | `WIDTH` | 已缓冲的输出数据。 |

| 封装 | 独立缓冲通道 | 在 `soc_top` 的使用 |
|---|---|---|
| `soc_axi_pingpong_buffer` | 正向 `AR/AW/W`，反向 `R/B` | 参数控制的 NPU 或 RAM 完整 AXI 缓冲。 |
| `soc_axi_read_pingpong_buffer` | 正向 `AR`，反向 `R` | 参数控制的 CPU 读通道缓冲。 |
| `soc_axi_write_pingpong_buffer` | 正向 `AW/W`，反向 `B` | 参数控制的 CPU 或 RAM 写通道缓冲。 |
| `soc_axil_pingpong_buffer` | 正向 `AW/W/AR`，反向 `B/R` | NPU 配置接口和 UART 接口。 |

每个列出的通道均有独立的两个槽，地址属性、字节使能、最后一次数据传输的标志和响应字段随各自通道保存。

## AXI 和 AXI-Lite 缓冲端口

四个封装共有以下端口：

| 端口 | 方向 | 位宽 | 含义 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 同步低有效复位。 |

其余端口按下表选择，方向均相对于模块；`ADDR_WIDTH` 和 `DATA_WIDTH` 默认为 32。

| 通道 | 端口 | 方向 | 位宽 | 含义 |
|---|---|---|---|---|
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
|---|---|
| `soc_axi_pingpong_buffer` | AR、R、AW、W、B 的全部行。 |
| `soc_axi_read_pingpong_buffer` | AR、R 的全部行。 |
| `soc_axi_write_pingpong_buffer` | AW、W、B 的全部行。 |
| `soc_axil_pingpong_buffer` | 使用下表列出的 AXI-Lite 端口。 |

`soc_axil_pingpong_buffer` 的完整 AXI-Lite 端口如下：

| 端口 | 方向 | 位宽 | 含义 |
|---|---|---|---|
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
