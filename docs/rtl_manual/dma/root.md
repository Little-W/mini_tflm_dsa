# DMA 根目录模块

### `dma_register_buffer`

源码：[dma_register_buffer.sv](../../../rtl/npu/dma/dma_register_buffer.sv)。`p_width` 指定数据位宽。输入由 `i_valid`、`o_ready`、`i_data` 组成，输出由 `o_valid`、`i_ready`、`o_data` 组成。

缓冲区包含头、尾两个数据位置。`o_ready = !tail_valid`，`o_valid = head_valid`；输入和输出分别在 `i_valid && o_ready`、`o_valid && i_ready` 时传输。下游暂停时可保存第二项；输出被接收时，如果尾项有效则将尾项移至头部，否则可在同一边沿接收新头项。复位异步清除有效位，数据寄存器由有效位限定其可见性。

### `operand_read_cache`

源码：[operand_read_cache.sv](../../../rtl/npu/dma/operand_read_cache.sv)。模块缓存任务内原始操作数字节，分别使用 A 和 B 两个区域；默认容量分别为 256 KiB 和 32 KiB。缓存使用 16 字节扇区，满足条件时可按 64 字节分配。

![操作数读取缓存响应选择](../figures/dma/operand-response-flow.png)

图示队首请求的响应选择。`requested` 为 `!q_wide[head] || (beat >= q_first[head] && beat < q_first[head] + 4)`；扩展读取中，客户端请求范围之外的数据继续由存储侧接收。可编辑图源为 [operand-response-flow.drawio](../figures/dma/operand-response-flow.drawio)，另提供 [SVG](../figures/dma/operand-response-flow.svg)。

配置输入包括 `flush`、`prefetch_enable`、`a_base`、`a_bytes`、`b_base`、`b_bytes`。`s_arvalid/ready` 和 `s_rvalid/ready` 是客户端读接口，`m_arvalid/ready` 和 `m_rvalid/ready` 是存储侧读接口，两侧各自携带地址、长度、大小、突发类型和响应字段。`idle` 表示请求、在途读取以及缓存标签和有效状态更新均已完成。

客户端地址通道输入 `s_arvalid`、`s_araddr`、`s_arlen`、`s_arsize`、`s_arburst`，输出 `s_arready`；响应通道输出 `s_rvalid`、`s_rdata`、`s_rresp`、`s_rlast`，输入 `s_rready`。存储侧输出 `m_arvalid`、`m_araddr`、`m_arlen`、`m_arsize`、`m_arburst`，输入 `m_arready`；响应通道输入 `m_rvalid`、`m_rdata`、`m_rresp`、`m_rlast`，输出 `m_rready`。地址宽度为 `AW`，数据宽度为 `DW`。

缓存命中要求地址按 16 字节对齐、突发包含四次数据传输、每次传输四字节、地址递增，并且访问位于配置区域内。命中时从同步存储读取并按请求顺序返回；未命中时从存储侧读取，并在接收有效数据时填充。启用预取且整个 64 字节区域处于配置范围时，外部读取可扩展为 16 次数据传输，客户端只接收所请求的四次。扩大分配范围时，客户端的最后一次数据传输可能早于外部 `m_rlast`，因此 `idle` 还要等待外部最后一次数据传输完成，以及缓存标签和有效状态更新。`flush` 清除请求和有效状态，同时采样新的区域与预取配置。


## 逐端口参考

位宽保留 RTL 中的参数表达式；数组维度按声明列出。具体命令接收、复位和响应行为见本文件的模块说明。

### `dma_register_buffer` 端口
| 端口 | 方向 | 位宽或类型 | 功能 | 时序与使用条件 |
|---|---|---|---|---|
| `clk` | input | `1 位` | 工作时钟 | 上升沿触发 |
| `rst_n` | input | `1 位` | 低有效复位 | 低电平有效；主要状态采用异步复位 |
| `i_valid` | input | `1 位` | 上游待缓存的传输数据有效 | 输入在 i_valid && o_ready 的上升沿接收 |
| `o_ready` | output | `1 位` | 寄存缓冲区可接收上游数据 | 输入在 i_valid && o_ready 的上升沿接收 |
| `i_data` | input | `[p_width-1:0]` | 上游提供的完整传输字段 | 输入在 i_valid && o_ready 的上升沿接收 |
| `o_valid` | output | `1 位` | 缓冲区向下游提供有效传输 | 输出在 o_valid && i_ready 的上升沿接收 |
| `i_ready` | input | `1 位` | 下游可接收当前缓存数据 | 输出在 o_valid && i_ready 的上升沿接收 |
| `o_data` | output | `[p_width-1:0]` | 当前向下游提供的完整传输字段 | 输出在 o_valid && i_ready 的上升沿接收 |

### `operand_read_cache` 端口
| 端口 | 方向 | 位宽或类型 | 功能 | 时序与使用条件 |
|---|---|---|---|---|
| `clk` | input | `1 位` | 工作时钟 | 上升沿触发 |
| `rst_n` | input | `1 位` | 低有效复位 | 低电平有效；状态在时钟上升沿复位 |
| `flush` | input | `1 位` | 清除当前任务的操作数缓存有效状态 | 配置在复位或 flush 有效的上升沿采样；flush 清除缓存状态 |
| `prefetch_enable` | input | `1 位` | 允许发起操作数顺序预取 | 配置在复位或 flush 有效的上升沿采样；flush 清除缓存状态 |
| `a_base` | input | `[AW-1:0]` | 第一操作数区域的首字节地址 | 配置在复位或 flush 有效的上升沿采样；flush 清除缓存状态 |
| `a_bytes` | input | `[AW-1:0]` | 第一操作数区域的字节数 | 配置在复位或 flush 有效的上升沿采样；flush 清除缓存状态 |
| `b_base` | input | `[AW-1:0]` | 第二操作数区域的首字节地址 | 配置在复位或 flush 有效的上升沿采样；flush 清除缓存状态 |
| `b_bytes` | input | `[AW-1:0]` | 第二操作数区域的字节数 | 配置在复位或 flush 有效的上升沿采样；flush 清除缓存状态 |
| `s_arvalid` | input | `1 位` | 客户端 AXI：读地址请求有效 | s_arvalid && s_arready 时于上升沿传输 |
| `s_arready` | output | `1 位` | 客户端 AXI：可接收读地址请求 | s_arvalid && s_arready 时于上升沿传输 |
| `s_araddr` | input | `[AW-1:0]` | 客户端 AXI：读突发首字节地址 | s_arvalid 有效时表示当前拍；s_arvalid && s_arready 时传输 |
| `s_arlen` | input | `[7:0]` | 客户端 AXI：读突发传输拍数减一 | s_arvalid 有效时表示当前拍；s_arvalid && s_arready 时传输 |
| `s_arsize` | input | `[2:0]` | 客户端 AXI：每个读数据拍字节数的二进制对数 | s_arvalid 有效时表示当前拍；s_arvalid && s_arready 时传输 |
| `s_arburst` | input | `[1:0]` | 客户端 AXI：读突发地址递增类型 | s_arvalid 有效时表示当前拍；s_arvalid && s_arready 时传输 |
| `s_rvalid` | output | `1 位` | 客户端 AXI：读响应数据有效 | s_rvalid && s_rready 时于上升沿传输 |
| `s_rready` | input | `1 位` | 客户端 AXI：可接收读响应数据 | s_rvalid && s_rready 时于上升沿传输 |
| `s_rdata` | output | `[DW-1:0]` | 客户端 AXI：读响应数据 | s_rvalid 有效时表示当前拍；s_rvalid && s_rready 时传输 |
| `s_rresp` | output | `[1:0]` | 客户端 AXI：读响应状态码 | s_rvalid 有效时表示当前拍；s_rvalid && s_rready 时传输 |
| `s_rlast` | output | `1 位` | 客户端 AXI：当前读突发的最后一个数据拍 | s_rvalid 有效时表示当前拍；s_rvalid && s_rready 时传输 |
| `m_arvalid` | output | `1 位` | 存储侧 AXI：读地址请求有效 | m_arvalid && m_arready 时于上升沿传输 |
| `m_arready` | input | `1 位` | 存储侧 AXI：可接收读地址请求 | m_arvalid && m_arready 时于上升沿传输 |
| `m_araddr` | output | `[AW-1:0]` | 存储侧 AXI：读突发首字节地址 | m_arvalid 有效时表示当前拍；m_arvalid && m_arready 时传输 |
| `m_arlen` | output | `[7:0]` | 存储侧 AXI：读突发传输拍数减一 | m_arvalid 有效时表示当前拍；m_arvalid && m_arready 时传输 |
| `m_arsize` | output | `[2:0]` | 存储侧 AXI：每个读数据拍字节数的二进制对数 | m_arvalid 有效时表示当前拍；m_arvalid && m_arready 时传输 |
| `m_arburst` | output | `[1:0]` | 存储侧 AXI：读突发地址递增类型 | m_arvalid 有效时表示当前拍；m_arvalid && m_arready 时传输 |
| `m_rvalid` | input | `1 位` | 存储侧 AXI：读响应数据有效 | m_rvalid && m_rready 时于上升沿传输 |
| `m_rready` | output | `1 位` | 存储侧 AXI：可接收读响应数据 | m_rvalid && m_rready 时于上升沿传输 |
| `m_rdata` | input | `[DW-1:0]` | 存储侧 AXI：读响应数据 | m_rvalid 有效时表示当前拍；m_rvalid && m_rready 时传输 |
| `m_rresp` | input | `[1:0]` | 存储侧 AXI：读响应状态码 | m_rvalid 有效时表示当前拍；m_rvalid && m_rready 时传输 |
| `m_rlast` | input | `1 位` | 存储侧 AXI：当前读突发的最后一个数据拍 | m_rvalid 有效时表示当前拍；m_rvalid && m_rready 时传输 |
| `idle` | output | `1 位` | 缓存没有未完成的读取或预取事务 | 组合输出；模块无待完成事务时有效 |
