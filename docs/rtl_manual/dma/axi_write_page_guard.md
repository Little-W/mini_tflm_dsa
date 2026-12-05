# axi_write_page_guard

### `axi_write_page_guard`

源码：[axi_write_page_guard.sv](../../../rtl/npu/dma/block/axi_write_page_guard.sv)。`s_aw*`、`s_w*`、`s_b*` 为客户端 AXI 写通道，`m_aw*`、`m_w*`、`m_b*` 为存储侧写通道，`idle` 表示没有待完成的写请求或响应。

![写突发页边界处理](../figures/dma/write-page-guard-flow.png)

图中展示页内直通及跨页拆分的状态转换。跨页地址的接收条件为 `s_awvalid && s_awready && !page_local`，此时 `s_awready` 仅在此前的直通响应全部完成后有效。`DATA` 状态在 `s_wvalid && m_wready && segment_left_q == 1` 时进入响应状态。可编辑图源为 [write-page-guard-flow.drawio](../figures/dma/write-page-guard-flow.drawio)，另提供 [SVG](../figures/dma/write-page-guard-flow.svg)。

页内写突发直接传递；写数据仅在存在已接收地址而尚未完成数据的突发时发送。跨页命令等待先前直通响应完成后接收，再依次经过 `ADDRESS`、`DATA` 和 `RESPONSE` 状态。每段生成独立的物理 `m_awlen` 和 `m_wlast`，各段响应中第一个非零 `m_bresp` 被保存，最后由 `s_bvalid/s_bready` 返回一次合并响应。复位为低有效异步复位。


## 逐端口参考

位宽保留 RTL 中的参数表达式；数组维度按声明列出。具体命令接收、复位和响应行为见本文件的模块说明。

### `axi_write_page_guard` 端口
| 端口 | 方向 | 位宽或类型 | 功能 | 时序与使用条件 |
|---|---|---|---|---|
| `clk` | input | `1 位` | 工作时钟 | 上升沿触发 |
| `rst_n` | input | `1 位` | 低有效复位 | 低电平有效；主要状态采用异步复位 |
| `s_awvalid` | input | `1 位` | 客户端 AXI：写地址请求有效 | s_awvalid && s_awready 时于上升沿传输 |
| `s_awready` | output | `1 位` | 客户端 AXI：可接收写地址请求 | s_awvalid && s_awready 时于上升沿传输 |
| `s_awaddr` | input | `[ADDR_W-1:0]` | 客户端 AXI：写突发首字节地址 | s_awvalid 有效时表示当前拍；s_awvalid && s_awready 时传输 |
| `s_awlen` | input | `[7:0]` | 客户端 AXI：写突发传输拍数减一 | s_awvalid 有效时表示当前拍；s_awvalid && s_awready 时传输 |
| `s_awsize` | input | `[2:0]` | 客户端 AXI：每个写数据拍字节数的二进制对数 | s_awvalid 有效时表示当前拍；s_awvalid && s_awready 时传输 |
| `s_awburst` | input | `[1:0]` | 客户端 AXI：写突发地址递增类型 | s_awvalid 有效时表示当前拍；s_awvalid && s_awready 时传输 |
| `s_wvalid` | input | `1 位` | 客户端 AXI：写数据有效 | s_wvalid && s_wready 时于上升沿传输 |
| `s_wready` | output | `1 位` | 客户端 AXI：可接收写数据 | s_wvalid && s_wready 时于上升沿传输 |
| `s_wdata` | input | `[DATA_W-1:0]` | 客户端 AXI：待写入的总线数据 | s_wvalid 有效时表示当前拍；s_wvalid && s_wready 时传输 |
| `s_wstrb` | input | `[DATA_W/8-1:0]` | 客户端 AXI：写数据逐字节使能 | s_wvalid 有效时表示当前拍；s_wvalid && s_wready 时传输 |
| `s_wlast` | input | `1 位` | 客户端 AXI：当前写突发的最后一个数据拍 | s_wvalid 有效时表示当前拍；s_wvalid && s_wready 时传输 |
| `s_bvalid` | output | `1 位` | 客户端 AXI：写响应有效 | s_bvalid && s_bready 时于上升沿传输 |
| `s_bready` | input | `1 位` | 客户端 AXI：可接收写响应 | s_bvalid && s_bready 时于上升沿传输 |
| `s_bresp` | output | `[1:0]` | 客户端 AXI：写响应状态码 | s_bvalid 有效时表示当前拍；s_bvalid && s_bready 时传输 |
| `m_awvalid` | output | `1 位` | 存储侧 AXI：写地址请求有效 | m_awvalid && m_awready 时于上升沿传输 |
| `m_awready` | input | `1 位` | 存储侧 AXI：可接收写地址请求 | m_awvalid && m_awready 时于上升沿传输 |
| `m_awaddr` | output | `[ADDR_W-1:0]` | 存储侧 AXI：写突发首字节地址 | m_awvalid 有效时表示当前拍；m_awvalid && m_awready 时传输 |
| `m_awlen` | output | `[7:0]` | 存储侧 AXI：写突发传输拍数减一 | m_awvalid 有效时表示当前拍；m_awvalid && m_awready 时传输 |
| `m_awsize` | output | `[2:0]` | 存储侧 AXI：每个写数据拍字节数的二进制对数 | m_awvalid 有效时表示当前拍；m_awvalid && m_awready 时传输 |
| `m_awburst` | output | `[1:0]` | 存储侧 AXI：写突发地址递增类型 | m_awvalid 有效时表示当前拍；m_awvalid && m_awready 时传输 |
| `m_wvalid` | output | `1 位` | 存储侧 AXI：写数据有效 | m_wvalid && m_wready 时于上升沿传输 |
| `m_wready` | input | `1 位` | 存储侧 AXI：可接收写数据 | m_wvalid && m_wready 时于上升沿传输 |
| `m_wdata` | output | `[DATA_W-1:0]` | 存储侧 AXI：待写入的总线数据 | m_wvalid 有效时表示当前拍；m_wvalid && m_wready 时传输 |
| `m_wstrb` | output | `[DATA_W/8-1:0]` | 存储侧 AXI：写数据逐字节使能 | m_wvalid 有效时表示当前拍；m_wvalid && m_wready 时传输 |
| `m_wlast` | output | `1 位` | 存储侧 AXI：当前写突发的最后一个数据拍 | m_wvalid 有效时表示当前拍；m_wvalid && m_wready 时传输 |
| `m_bvalid` | input | `1 位` | 存储侧 AXI：写响应有效 | m_bvalid && m_bready 时于上升沿传输 |
| `m_bready` | output | `1 位` | 存储侧 AXI：可接收写响应 | m_bvalid && m_bready 时于上升沿传输 |
| `m_bresp` | input | `[1:0]` | 存储侧 AXI：写响应状态码 | m_bvalid 有效时表示当前拍；m_bvalid && m_bready 时传输 |
| `idle` | output | `1 位` | 当前没有待发送的拆分写请求或待接收写响应 | 组合输出；模块无待完成事务时有效 |
