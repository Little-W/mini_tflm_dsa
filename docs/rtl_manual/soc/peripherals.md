# 外设

## 外设公共端口

`soc_axil_ctrl` 和 `soc_axil_simpleuart` 均使用下列时钟、复位和 AXI-Lite 从接口端口。方向以模块为参照；`AXIL_ADDR_WIDTH` 和 `AXIL_DATA_WIDTH` 的默认值均为 32，写字节使能宽度为 `AXIL_DATA_WIDTH/8`。

| 端口 | 方向 | 位宽 | 含义 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 异步低有效复位。 |
| `s_axil_awaddr` | 输入 | `AXIL_ADDR_WIDTH` | 写地址。 |
| `s_axil_awprot` | 输入 | 3 | 写访问保护属性，模块内部未使用。 |
| `s_axil_awvalid` | 输入 | 1 | 写地址有效。 |
| `s_axil_awready` | 输出 | 1 | 可接收写地址。 |
| `s_axil_wdata` | 输入 | `AXIL_DATA_WIDTH` | 写数据。 |
| `s_axil_wstrb` | 输入 | `AXIL_DATA_WIDTH/8` | 写数据的字节使能。 |
| `s_axil_wvalid` | 输入 | 1 | 写数据有效。 |
| `s_axil_wready` | 输出 | 1 | 可接收写数据。 |
| `s_axil_bresp` | 输出 | 2 | 写响应状态，固定为 `OKAY`。 |
| `s_axil_bvalid` | 输出 | 1 | 写响应有效。 |
| `s_axil_bready` | 输入 | 1 | 可接收写响应。 |
| `s_axil_araddr` | 输入 | `AXIL_ADDR_WIDTH` | 读地址。 |
| `s_axil_arprot` | 输入 | 3 | 读访问保护属性，模块内部未使用。 |
| `s_axil_arvalid` | 输入 | 1 | 读地址有效。 |
| `s_axil_arready` | 输出 | 1 | 可接收读地址。 |
| `s_axil_rdata` | 输出 | `AXIL_DATA_WIDTH` | 读数据。 |
| `s_axil_rresp` | 输出 | 2 | 读响应状态，固定为 `OKAY`。 |
| `s_axil_rvalid` | 输出 | 1 | 读响应有效。 |
| `s_axil_rready` | 输入 | 1 | 可接收读响应。 |

## `soc_axil_ctrl`

此模块提供 32 位 AXI-Lite、`cpu_trap` 输入和 `soc_finish/soc_status/soc_progress` 输出，复位异步低有效。写地址和写数据分别接收、保存，二者均已保存且没有待接收写响应时执行写入；`BVALID` 保持至 `BREADY`。读地址握手时寄存读数据和响应，`RVALID` 保持至 `RREADY`。地址使用 `[3:2]`，所有响应为 `OKAY`。

![控制寄存器写入及响应](../figures/soc/ctrl-write.png)

[可编辑的控制寄存器写入流程](../figures/soc/ctrl-write.drawio)。AW 和 W 可先后或同时握手，收齐后按地址更新寄存器。

除公共端口外，模块还具有以下端口：

| 端口 | 方向 | 位宽 | 含义 |
|---|---|---|---|
| `cpu_trap` | 输入 | 1 | 处理器异常停止状态。 |
| `soc_finish` | 输出 | 1 | 软件写入状态寄存器后置位的程序完成标志。 |
| `soc_status` | 输出 | 32 | 软件可读写的程序状态码。 |
| `soc_progress` | 输出 | 32 | 软件可读写的程序进度值。 |

| 字节偏移 | 读写内容 |
|---|---|
| `0x0` | 读状态；按字节使能写状态并置位完成标志。 |
| `0x4` | 读完成标志。 |
| `0x8` | 读 CPU 异常停止状态。 |
| `0xc` | 读写进度寄存器。 |

## `soc_axil_simpleuart`

此模块提供 AXI-Lite、`uart_tx/uart_rx` 和 `cfg_divider`，内部实例化目录外的 `simpleuart`。复位异步低有效。写地址和写数据可分别或同时到达；偏移 `0x4` 按字节使能写入分频器，偏移 `0x8` 访问数据。数据写入等待内部 `reg_dat_wait` 解除后产生写响应。读地址接收时寄存读数据与响应，读取数据寄存器还产生寄存的读使能脉冲；读写响应均保持至对应 `ready`。

![UART 写入与等待](../figures/soc/uart-write.png)

[可编辑的 UART 写入流程](../figures/soc/uart-write.drawio)。`wr_ready` 在地址和数据已保存或当拍握手，且没有待接收写响应时有效。数据寄存器写入在 `uart_data_wait` 有效期间保持请求，等待解除后产生 `wr_accept`；分频器及其他地址不受此等待信号限制。

下图以复位释放后的分频寄存器写入为例：地址与数据分开接收，响应有效后等待接收方就绪。等待时间由接收方控制，图中的间隔仅为示例。

![UART AXI-Lite 写入时序](../figures/soc/timing/uart.png)

[WaveJSON 源文件](../figures/soc/timing/uart.json5) · [SVG](../figures/soc/timing/uart.svg) · [离线交互页面](../figures/soc/timing/uart.html)

除公共端口外，模块还具有以下端口：

| 端口 | 方向 | 位宽 | 含义 |
|---|---|---|---|
| `uart_tx` | 输出 | 1 | UART 串行发送数据。 |
| `uart_rx` | 输入 | 1 | UART 串行接收数据。 |
| `cfg_divider` | 输出 | 32 | UART 波特率时钟分频配置值。 |
