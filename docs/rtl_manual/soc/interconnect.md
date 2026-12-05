# AXI 互连

## `soc_axi_interconnect`

![互连 CPU 读地址分发](../figures/soc/interconnect-read.png)

[可编辑的 CPU 读地址分发图](../figures/soc/interconnect-read.drawio)。接收 CPU 读地址要求 `!npu_bus_lock && !cpu_arq_full`；队列非空、`!npu_bus_lock` 且 `cpu_rd_issue_avail` 有效时允许发出。错误目标还要求错误读响应队列空闲；地址发出并完成目标握手后，队列才移除对应条目。

接口包含 CPU 的 `s0_axi_*`、NPU 的 `s1_axi_*`、RAM 的 `m_ram_*`，以及 `m_npu_*`、`m_uart_*`、`m_ctrl_*` 三组 AXI-Lite 端口。CPU 数据宽度为 32 位，RAM 和 NPU 数据宽度由 `DATA_WIDTH` 决定；无 AXI ID。CPU 地址按 RAM、NPU、UART、控制器及未分配地址的顺序译码。CPU 读地址有两个条目；RAM 读写分别记录请求来源和未完成数量，最终读响应或写响应被接收后释放相应访问权。CPU 与宽 RAM 接口之间按地址选择 32 位数据通道。未分配地址的读请求返回 `DECERR` 与 `0xDEAD_BEEF`；外设读响应的 `RLAST` 固定为 1。`soc_top` 将 CPU RAM 读写重叠参数设为零。

![RAM 读写来源选择与响应返回](../figures/soc/interconnect-ram-owner.png)

[可编辑的 RAM 仲裁图](../figures/soc/interconnect-ram-owner.drawio)。读写各自独立仲裁；空闲且两方同时请求时，选择上次非所有者。事务进行时按保存的所有者选择来源，RAM 的响应也按相应所有者返回。实际发出地址还受空闲槽和让出条件限制。

下图示例展示 UART 读地址队列满、`npu_bus_lock` 有效和既有响应完成时的行为。示例假设 `p_cpu_read_overlap=1`、目标和响应接收方均保持就绪；等待时间由请求与响应的实际握手决定。`soc_top` 配置 `p_cpu_read_overlap=0`。

![互连读地址排队与锁定时序](../figures/soc/timing/interconnect.png)

[WaveJSON 源文件](../figures/soc/timing/interconnect.json5) · [SVG](../figures/soc/timing/interconnect.svg) · [离线交互页面](../figures/soc/timing/interconnect.html)

下表的方向均相对于 `soc_axi_interconnect` 模块，位宽以位为单位。

| 端口 | 方向 | 位宽 | 含义 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 低电平有效复位。 |
| `npu_bus_lock` | 输入 | 1 | 有效时暂停接收新的 CPU 读地址，并暂停向所有目的地发出 CPU 读、写地址；已经开始的写事务仍可传输写数据。 |
| `s0_axi_arvalid` | 输入 | 1 | CPU 读地址有效。 |
| `s1_axi_arvalid` | 输入 | 1 | NPU 读地址有效。 |
| `s0_axi_arready` | 输出 | 1 | 互连可以接收 CPU 读地址。 |
| `s1_axi_arready` | 输出 | 1 | 互连可以接收 NPU 读地址。 |
| `s0_axi_araddr` | 输入 | `ADDR_WIDTH` | CPU 读地址。 |
| `s1_axi_araddr` | 输入 | `ADDR_WIDTH` | NPU 读地址。 |
| `s0_axi_arcache` | 输入 | 4 | CPU 读事务缓存属性。 |
| `s1_axi_arcache` | 输入 | 4 | NPU 读事务缓存属性。 |
| `s0_axi_arprot` | 输入 | 3 | CPU 读访问保护属性。 |
| `s1_axi_arprot` | 输入 | 3 | NPU 读访问保护属性。 |
| `s0_axi_arlock` | 输入 | 2 | CPU 读事务锁定属性。 |
| `s1_axi_arlock` | 输入 | 2 | NPU 读事务锁定属性。 |
| `s0_axi_arburst` | 输入 | 2 | CPU 读突发地址模式。 |
| `s1_axi_arburst` | 输入 | 2 | NPU 读突发地址模式。 |
| `s0_axi_arlen` | 输入 | 8 | CPU 读突发拍数减一。 |
| `s1_axi_arlen` | 输入 | 8 | NPU 读突发拍数减一。 |
| `s0_axi_arsize` | 输入 | 3 | CPU 每拍读取字节数的以二为底的对数。 |
| `s1_axi_arsize` | 输入 | 3 | NPU 每拍读取字节数的以二为底的对数。 |
| `s0_axi_rvalid` | 输出 | 1 | 发往 CPU 的读响应有效。 |
| `s1_axi_rvalid` | 输出 | 1 | 发往 NPU 的读响应有效。 |
| `s0_axi_rready` | 输入 | 1 | CPU 可以接收读响应。 |
| `s1_axi_rready` | 输入 | 1 | NPU 可以接收读响应。 |
| `s0_axi_rdata` | 输出 | 32 | CPU 读取数据。 |
| `s1_axi_rdata` | 输出 | `DATA_WIDTH` | NPU 读取数据。 |
| `s0_axi_rresp` | 输出 | 2 | 发往 CPU 的读响应状态。 |
| `s1_axi_rresp` | 输出 | 2 | 发往 NPU 的读响应状态。 |
| `s0_axi_rlast` | 输出 | 1 | 标识 CPU 读突发的最后一拍。 |
| `s1_axi_rlast` | 输出 | 1 | 标识 NPU 读突发的最后一拍。 |
| `s0_axi_awvalid` | 输入 | 1 | CPU 写地址有效。 |
| `s1_axi_awvalid` | 输入 | 1 | NPU 写地址有效。 |
| `s0_axi_awready` | 输出 | 1 | 互连可以接收 CPU 写地址。 |
| `s1_axi_awready` | 输出 | 1 | 互连可以接收 NPU 写地址。 |
| `s0_axi_awaddr` | 输入 | `ADDR_WIDTH` | CPU 写地址。 |
| `s1_axi_awaddr` | 输入 | `ADDR_WIDTH` | NPU 写地址。 |
| `i_cpu_aw_dest_flags` | 输入 | 5 | 与 CPU 写地址同步保存的目的端口标志。 |
| `s0_axi_awcache` | 输入 | 4 | CPU 写事务缓存属性。 |
| `s1_axi_awcache` | 输入 | 4 | NPU 写事务缓存属性。 |
| `s0_axi_awprot` | 输入 | 3 | CPU 写访问保护属性。 |
| `s1_axi_awprot` | 输入 | 3 | NPU 写访问保护属性。 |
| `s0_axi_awlock` | 输入 | 2 | CPU 写事务锁定属性。 |
| `s1_axi_awlock` | 输入 | 2 | NPU 写事务锁定属性。 |
| `s0_axi_awburst` | 输入 | 2 | CPU 写突发地址模式。 |
| `s1_axi_awburst` | 输入 | 2 | NPU 写突发地址模式。 |
| `s0_axi_awlen` | 输入 | 8 | CPU 写突发拍数减一。 |
| `s1_axi_awlen` | 输入 | 8 | NPU 写突发拍数减一。 |
| `s0_axi_awsize` | 输入 | 3 | CPU 每拍写入字节数的以二为底的对数。 |
| `s1_axi_awsize` | 输入 | 3 | NPU 每拍写入字节数的以二为底的对数。 |
| `s0_axi_wvalid` | 输入 | 1 | CPU 写数据有效。 |
| `s1_axi_wvalid` | 输入 | 1 | NPU 写数据有效。 |
| `s0_axi_wready` | 输出 | 1 | 互连可以接收 CPU 写数据。 |
| `s1_axi_wready` | 输出 | 1 | 互连可以接收 NPU 写数据。 |
| `s0_axi_wdata` | 输入 | 32 | CPU 写入数据。 |
| `s1_axi_wdata` | 输入 | `DATA_WIDTH` | NPU 写入数据。 |
| `s0_axi_wstrb` | 输入 | 4 | CPU 写入字节使能。 |
| `s1_axi_wstrb` | 输入 | `DATA_WIDTH/8` | NPU 写入字节使能。 |
| `s0_axi_wlast` | 输入 | 1 | 标识 CPU 写突发的最后一拍。 |
| `s1_axi_wlast` | 输入 | 1 | 标识 NPU 写突发的最后一拍。 |
| `s0_axi_bvalid` | 输出 | 1 | 发往 CPU 的写响应有效。 |
| `s1_axi_bvalid` | 输出 | 1 | 发往 NPU 的写响应有效。 |
| `s0_axi_bready` | 输入 | 1 | CPU 可以接收写响应。 |
| `s1_axi_bready` | 输入 | 1 | NPU 可以接收写响应。 |
| `s0_axi_bresp` | 输出 | 2 | 发往 CPU 的写响应状态。 |
| `s1_axi_bresp` | 输出 | 2 | 发往 NPU 的写响应状态。 |
| `m_ram_arvalid` | 输出 | 1 | 共享 RAM 读地址有效。 |
| `m_ram_arready` | 输入 | 1 | 共享 RAM 可以接收读地址。 |
| `m_ram_araddr` | 输出 | `ADDR_WIDTH` | 共享 RAM 读地址。 |
| `m_ram_arcache` | 输出 | 4 | 共享 RAM 读事务缓存属性。 |
| `m_ram_arprot` | 输出 | 3 | 共享 RAM 读访问保护属性。 |
| `m_ram_arlock` | 输出 | 2 | 共享 RAM 读事务锁定属性。 |
| `m_ram_arburst` | 输出 | 2 | 共享 RAM 读突发地址模式。 |
| `m_ram_arlen` | 输出 | 8 | 共享 RAM 读突发拍数减一。 |
| `m_ram_arsize` | 输出 | 3 | 共享 RAM 每拍读取字节数的以二为底的对数。 |
| `m_ram_rvalid` | 输入 | 1 | 共享 RAM 读响应有效。 |
| `m_ram_rready` | 输出 | 1 | 可以接收共享 RAM 读响应。 |
| `m_ram_rdata` | 输入 | `DATA_WIDTH` | 共享 RAM 读取数据。 |
| `m_ram_rresp` | 输入 | 2 | 共享 RAM 读响应状态。 |
| `m_ram_rlast` | 输入 | 1 | 共享 RAM 读突发的最后一拍。 |
| `m_ram_awvalid` | 输出 | 1 | 共享 RAM 写地址有效。 |
| `m_ram_awready` | 输入 | 1 | 共享 RAM 可以接收写地址。 |
| `m_ram_awaddr` | 输出 | `ADDR_WIDTH` | 共享 RAM 写地址。 |
| `m_ram_awcache` | 输出 | 4 | 共享 RAM 写事务缓存属性。 |
| `m_ram_awprot` | 输出 | 3 | 共享 RAM 写访问保护属性。 |
| `m_ram_awlock` | 输出 | 2 | 共享 RAM 写事务锁定属性。 |
| `m_ram_awburst` | 输出 | 2 | 共享 RAM 写突发地址模式。 |
| `m_ram_awlen` | 输出 | 8 | 共享 RAM 写突发拍数减一。 |
| `m_ram_awsize` | 输出 | 3 | 共享 RAM 每拍写入字节数的以二为底的对数。 |
| `m_ram_wvalid` | 输出 | 1 | 共享 RAM 写数据有效。 |
| `m_ram_wready` | 输入 | 1 | 共享 RAM 可以接收写数据。 |
| `m_ram_wdata` | 输出 | `DATA_WIDTH` | 共享 RAM 写入数据。 |
| `m_ram_wstrb` | 输出 | `DATA_WIDTH/8` | 共享 RAM 写入字节使能。 |
| `m_ram_wlast` | 输出 | 1 | 共享 RAM 写突发的最后一拍。 |
| `m_ram_bvalid` | 输入 | 1 | 共享 RAM 写响应有效。 |
| `m_ram_bready` | 输出 | 1 | 可以接收共享 RAM 写响应。 |
| `m_ram_bresp` | 输入 | 2 | 共享 RAM 写响应状态。 |
| `m_npu_awaddr` | 输出 | 16 | NPU 控制寄存器写地址。 |
| `m_uart_awaddr` | 输出 | 32 | UART 寄存器写地址。 |
| `m_ctrl_awaddr` | 输出 | 32 | SoC 控制寄存器写地址。 |
| `m_npu_awprot` | 输出 | 3 | NPU 控制寄存器写访问保护属性。 |
| `m_uart_awprot` | 输出 | 3 | UART 寄存器写访问保护属性。 |
| `m_ctrl_awprot` | 输出 | 3 | SoC 控制寄存器写访问保护属性。 |
| `m_npu_awvalid` | 输出 | 1 | NPU 控制寄存器写地址有效。 |
| `m_uart_awvalid` | 输出 | 1 | UART 寄存器写地址有效。 |
| `m_ctrl_awvalid` | 输出 | 1 | SoC 控制寄存器写地址有效。 |
| `m_npu_awready` | 输入 | 1 | NPU 控制寄存器接口可以接收写地址。 |
| `m_uart_awready` | 输入 | 1 | UART 接口可以接收写地址。 |
| `m_ctrl_awready` | 输入 | 1 | SoC 控制寄存器接口可以接收写地址。 |
| `m_npu_wdata` | 输出 | 32 | NPU 控制寄存器写入数据。 |
| `m_uart_wdata` | 输出 | 32 | UART 寄存器写入数据。 |
| `m_ctrl_wdata` | 输出 | 32 | SoC 控制寄存器写入数据。 |
| `m_npu_wstrb` | 输出 | 4 | NPU 控制寄存器写入字节使能。 |
| `m_uart_wstrb` | 输出 | 4 | UART 寄存器写入字节使能。 |
| `m_ctrl_wstrb` | 输出 | 4 | SoC 控制寄存器写入字节使能。 |
| `m_npu_wvalid` | 输出 | 1 | NPU 控制寄存器写数据有效。 |
| `m_uart_wvalid` | 输出 | 1 | UART 寄存器写数据有效。 |
| `m_ctrl_wvalid` | 输出 | 1 | SoC 控制寄存器写数据有效。 |
| `m_npu_wready` | 输入 | 1 | NPU 控制寄存器接口可以接收写数据。 |
| `m_uart_wready` | 输入 | 1 | UART 接口可以接收写数据。 |
| `m_ctrl_wready` | 输入 | 1 | SoC 控制寄存器接口可以接收写数据。 |
| `m_npu_bresp` | 输入 | 2 | NPU 控制寄存器写响应状态。 |
| `m_uart_bresp` | 输入 | 2 | UART 寄存器写响应状态。 |
| `m_ctrl_bresp` | 输入 | 2 | SoC 控制寄存器写响应状态。 |
| `m_npu_bvalid` | 输入 | 1 | NPU 控制寄存器写响应有效。 |
| `m_uart_bvalid` | 输入 | 1 | UART 寄存器写响应有效。 |
| `m_ctrl_bvalid` | 输入 | 1 | SoC 控制寄存器写响应有效。 |
| `m_npu_bready` | 输出 | 1 | 互连可以接收 NPU 控制寄存器写响应。 |
| `m_uart_bready` | 输出 | 1 | 互连可以接收 UART 寄存器写响应。 |
| `m_ctrl_bready` | 输出 | 1 | 互连可以接收 SoC 控制寄存器写响应。 |
| `m_npu_araddr` | 输出 | 16 | NPU 控制寄存器读地址。 |
| `m_uart_araddr` | 输出 | 32 | UART 寄存器读地址。 |
| `m_ctrl_araddr` | 输出 | 32 | SoC 控制寄存器读地址。 |
| `m_npu_arprot` | 输出 | 3 | NPU 控制寄存器读访问保护属性。 |
| `m_uart_arprot` | 输出 | 3 | UART 寄存器读访问保护属性。 |
| `m_ctrl_arprot` | 输出 | 3 | SoC 控制寄存器读访问保护属性。 |
| `m_npu_arvalid` | 输出 | 1 | NPU 控制寄存器读地址有效。 |
| `m_uart_arvalid` | 输出 | 1 | UART 寄存器读地址有效。 |
| `m_ctrl_arvalid` | 输出 | 1 | SoC 控制寄存器读地址有效。 |
| `m_npu_arready` | 输入 | 1 | NPU 控制寄存器接口可以接收读地址。 |
| `m_uart_arready` | 输入 | 1 | UART 接口可以接收读地址。 |
| `m_ctrl_arready` | 输入 | 1 | SoC 控制寄存器接口可以接收读地址。 |
| `m_npu_rdata` | 输入 | 32 | NPU 控制寄存器读取数据。 |
| `m_uart_rdata` | 输入 | 32 | UART 寄存器读取数据。 |
| `m_ctrl_rdata` | 输入 | 32 | SoC 控制寄存器读取数据。 |
| `m_npu_rresp` | 输入 | 2 | NPU 控制寄存器读响应状态。 |
| `m_uart_rresp` | 输入 | 2 | UART 寄存器读响应状态。 |
| `m_ctrl_rresp` | 输入 | 2 | SoC 控制寄存器读响应状态。 |
| `m_npu_rvalid` | 输入 | 1 | NPU 控制寄存器读响应有效。 |
| `m_uart_rvalid` | 输入 | 1 | UART 寄存器读响应有效。 |
| `m_ctrl_rvalid` | 输入 | 1 | SoC 控制寄存器读响应有效。 |
| `m_npu_rready` | 输出 | 1 | 互连可以接收 NPU 控制寄存器读响应。 |
| `m_uart_rready` | 输出 | 1 | 互连可以接收 UART 寄存器读响应。 |
| `m_ctrl_rready` | 输出 | 1 | 互连可以接收 SoC 控制寄存器读响应。 |

## 地址辅助模块

`soc_axi_step_address` 接收地址、传输大小和突发类型，组合产生下一地址；`FIXED` 保持地址，其他类型按传输字节数对齐并递增，不执行 `WRAP` 回绕。互连在读写地址计算中实例化它。

`soc_cpu_write_address_metadata` 将 CPU 地址译码为 RAM、NPU、UART、控制和错误五位目的标志，以两个槽保存结果；`i_push` 与 `i_pop` 分别推进写、读选择。该模块与 CPU 写地址缓冲并列，调用方须使其事件与地址缓冲一致；复位为同步低有效。

`soc_axi_step_address` 端口如下：

| 端口 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `i_addr` | 输入 | `p_width` | 当前传输字节地址。 |
| `i_size` | 输入 | 3 | 每拍字节数的二进制对数。 |
| `i_burst` | 输入 | 2 | 突发地址模式。 |
| `o_addr` | 输出 | `p_width` | 计算得到的下一拍地址。 |

`soc_cpu_write_address_metadata` 端口如下：

| 端口 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `clk` | 输入 | 1 | 时钟。 |
| `rst_n` | 输入 | 1 | 同步低有效复位。 |
| `i_push` | 输入 | 1 | 接收地址及其目的标志。 |
| `i_pop` | 输入 | 1 | 发送地址及其目的标志。 |
| `i_addr` | 输入 | `ADDR_WIDTH` | 待接收的 CPU 字节地址。 |
| `o_input_dest_flags` | 输出 | 5 | 输入地址译码结果。 |
| `o_dest_flags` | 输出 | 5 | 与当前输出地址对应的目的标志。 |
