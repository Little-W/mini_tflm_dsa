# `vector_banked_writeback`

[卷积模块总览](../conv.md)

## 功能与时序

两种写回模块均接收 `request_valid`、`request_address`、`request_bytes`、`request_byte_output`、`result_words`、`request_coalesce` 和 `request_last`；`request_valid && request_ready` 表示请求被接收。允许合并时，相邻地址的数据可保存在同一待发送事务；`flush` 促使已缓存数据发送。`wr_req`、`wr_granted` 和 `wr_start` 连接 DMA 写入仲裁，`src_wvalid && src_wready` 传输 `src_wdata` 和 `src_wmask`，`wr_done`、`wr_error` 返回事务结果。模块以 `busy`、`done`、`error` 报告状态。`vector_banked_writeback` 使用两组字节存储区，并在请求的最后一个总线字存入相应存储区时拉高 `request_ready`，请求方在此前需要保持请求内容稳定。

## 逐信号接口

来源：`rtl/npu/conv/vector/writeback/vector_banked_writeback.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 模块工作时钟。 |
| `rst_n` | 输入 | `1` | 低有效复位输入。 |
| `request_valid` | 输入 | `1` | 本次向量结果写回请求有效。 |
| `request_ready` | 输出 | `1` | 能够接收本次向量结果及写回描述符。 |
| `request_address` | 输入 | `[31:0]` | 本次结果的目标字节地址。 |
| `request_bytes` | 输入 | `[COUNT_WIDTH-1:0]` | 本次结果包含的有效字节数。 |
| `request_byte_output` | 输入 | `1` | 每个三十二位结果仅输出其低八位。 |
| `result_words` | 输入 | `[32*TILE-1:0]` | 按通道排列的三十二位计算结果。 |
| `request_coalesce` | 输入 | `1` | 允许与相邻地址的待写结果合并。 |
| `request_last` | 输入 | `1` | 该请求为当前结果序列的最后一项。 |
| `flush` | 输入 | `1` | 将当前已缓存的结果发送到写入器。 |
| `busy` | 输出 | `1` | 仍有待发送结果或在途写事务。 |
| `done` | 输出 | `1` | 当前结果序列的写回完成。 |
| `error` | 输出 | `1` | 当前结果序列发生写回错误。 |
| `wr_req` | 输出 | `1` | 向共享 DMA 仲裁器请求写入资源。 |
| `wr_start` | 输出 | `1` | 在获得授权后启动本次写事务。 |
| `wr_granted` | 输入 | `1` | 共享 DMA 仲裁器授予写入资源。 |
| `wr_base_addr` | 输出 | `[31:0]` | 当前写事务的起始字节地址。 |
| `wr_row_stride` | 输出 | `[31:0]` | 当前写事务相邻行的字节间隔。 |
| `wr_rows_to_write` | 输出 | `[31:0]` | 当前写事务需要输出的行数。 |
| `wr_burst_len_m1` | 输出 | `[7:0]` | 当前写事务突发拍数减一。 |
| `src_wdata` | 输出 | `[BUS_WIDTH-1:0]` | 当前待发送的总线数据。 |
| `src_wmask` | 输出 | `[BUS_WIDTH/8-1:0]` | 当前总线数据的有效字节掩码。 |
| `src_wvalid` | 输出 | `1` | 当前待发送的总线数据有效。 |
| `src_wready` | 输入 | `1` | 下游写入器允许接收本拍数据。 |
| `wr_done` | 输入 | `1` | 下游写入器完成当前事务。 |
| `wr_error` | 输入 | `1` | 下游写入器报告当前事务错误。 |
