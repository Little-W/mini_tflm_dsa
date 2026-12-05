# 向量结果写回

## 结果写回

![写事务授权及数据传输](../figures/conv-vector/writeback-data-flow.png)

图源：[writeback-data-flow.drawio](../figures/conv-vector/writeback-data-flow.drawio)；[SVG](../figures/conv-vector/writeback-data-flow.svg)。图从待发送数据被发布到写事务后开始；`wr_start` 与授权在同一周期有效，上升沿进入 `DATA`。每拍在 `src_wvalid && src_wready` 的上升沿传输，末拍条件为 `remaining <= available`。

![写事务完成及后续处理](../figures/conv-vector/writeback-response-flow.png)

图源：[writeback-response-flow.drawio](../figures/conv-vector/writeback-response-flow.drawio)；[SVG](../figures/conv-vector/writeback-response-flow.svg)。`done` 与 `wr_done` 在 `RESPONSE` 状态同周期有效；当前事务无错误且有可发布的待发送数据时继续发起请求，否则返回空闲。两张图适用于下述两种写回模块的事务发送状态机，缓存与请求接收方式分别见各模块说明。

### `vector_writeback`

该模块缓存向量结果，将地址连续的请求合并，随后向 DMA 写入器发送一个事务。`TILE` 为结果通道数，`BUS_WIDTH` 为写入总线宽度，`COUNT_WIDTH` 为字节计数宽度；`p_coalesce_bytes_only` 限制允许合并的结果格式。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 提供写回时钟。 |
| `rst_n` | 输入 | 1 | 提供低有效异步复位。 |
| `request_valid` | 输入 | 1 | 指示结果写回请求有效。 |
| `request_ready` | 输出 | 1 | 指示可接收当前请求。 |
| `request_address` | 输入 | 32 | 指定结果目标字节地址。 |
| `request_bytes` | 输入 | `COUNT_WIDTH` | 指定结果的有效字节数。 |
| `request_byte_output` | 输入 | 1 | 选择输出每个结果字的低字节。 |
| `result_words` | 输入 | `32*TILE` | 提供按通道排列的计算结果。 |
| `request_coalesce` | 输入 | 1 | 允许合并地址连续的请求。 |
| `request_last` | 输入 | 1 | 指示当前请求为序列末项。 |
| `flush` | 输入 | 1 | 请求发送当前缓存结果。 |
| `busy` | 输出 | 1 | 指示存在待发送数据或写事务。 |
| `done` | 输出 | 1 | 指示当前写事务完成。 |
| `error` | 输出 | 1 | 指示完成的写事务发生错误。 |
| `wr_req` | 输出 | 1 | 请求共享 DMA 写入资源。 |
| `wr_start` | 输出 | 1 | 在授权后启动写事务。 |
| `wr_granted` | 输入 | 1 | 指示共享 DMA 写资源授权。 |
| `wr_base_addr` | 输出 | 32 | 提供当前写事务对齐后的起始地址。 |
| `wr_row_stride` | 输出 | 32 | 提供写入行步长，固定为零。 |
| `wr_rows_to_write` | 输出 | 32 | 提供写入行数，固定为一。 |
| `wr_burst_len_m1` | 输出 | 8 | 提供写入突发拍数减一。 |
| `src_wdata` | 输出 | `BUS_WIDTH` | 提供当前写数据。 |
| `src_wmask` | 输出 | `BUS_WIDTH/8` | 标记当前拍有效字节。 |
| `src_wvalid` | 输出 | 1 | 指示当前写数据有效。 |
| `src_wready` | 输入 | 1 | 指示写入器可接收当前数据。 |
| `wr_done` | 输入 | 1 | 指示下游写事务完成。 |
| `wr_error` | 输入 | 1 | 报告下游写事务错误。 |

在 `request_valid && request_ready` 的上升沿保存请求。待发送数据容量为 `4*TILE` 字节；追加请求须满足容量及地址连续性条件。序列末项、`flush`、缓冲区填满，或后续请求不能追加时，缓存内容进入当前写事务。状态依次为 `IDLE`、`REQUEST`、`DATA`、`RESPONSE`：授权时进入数据发送阶段，`src_wvalid && src_wready` 时推进字节计数，最后一拍被接收后等待 `wr_done`。发送停顿期间，当前事务数据及其位置保持。`done` 表示 `RESPONSE && wr_done`，`error` 为 `done && wr_error`。

### `vector_banked_writeback`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 提供写回时钟。 |
| `rst_n` | 输入 | 1 | 提供低有效异步复位。 |
| `request_valid` | 输入 | 1 | 指示结果写回请求有效。 |
| `request_ready` | 输出 | 1 | 指示当前请求可以完成接收。 |
| `request_address` | 输入 | 32 | 指定结果目标字节地址。 |
| `request_bytes` | 输入 | `COUNT_WIDTH` | 指定结果有效字节数。 |
| `request_byte_output` | 输入 | 1 | 选择输出每个结果字的低字节。 |
| `result_words` | 输入 | `32*TILE` | 提供按通道排列的结果。 |
| `request_coalesce` | 输入 | 1 | 允许合并地址连续的请求。 |
| `request_last` | 输入 | 1 | 标记当前请求为序列末项。 |
| `flush` | 输入 | 1 | 请求发送缓存结果。 |
| `busy` | 输出 | 1 | 指示请求准备、复制或写入仍在进行。 |
| `done` | 输出 | 1 | 指示当前写事务完成。 |
| `error` | 输出 | 1 | 指示完成的写事务发生错误。 |
| `wr_req` | 输出 | 1 | 请求共享 DMA 写入资源。 |
| `wr_start` | 输出 | 1 | 在授权后启动写事务。 |
| `wr_granted` | 输入 | 1 | 指示共享 DMA 写资源授权。 |
| `wr_base_addr` | 输出 | 32 | 提供当前写事务对齐后的起始地址。 |
| `wr_row_stride` | 输出 | 32 | 提供写入行步长，固定为零。 |
| `wr_rows_to_write` | 输出 | 32 | 提供写入行数，固定为一。 |
| `wr_burst_len_m1` | 输出 | 8 | 提供写入突发拍数减一。 |
| `src_wdata` | 输出 | `BUS_WIDTH` | 提供当前写数据。 |
| `src_wmask` | 输出 | `BUS_WIDTH/8` | 标记当前拍有效字节。 |
| `src_wvalid` | 输出 | 1 | 指示当前写数据有效。 |
| `src_wready` | 输入 | 1 | 指示写入器可接收当前数据。 |
| `wr_done` | 输入 | 1 | 指示下游写事务完成。 |
| `wr_error` | 输入 | 1 | 报告下游写事务错误。 |

该模块提供与 `vector_writeback` 相同名称和方向的请求、DMA 写入和数据接口，使用两组字节存储区分别保存待发送数据与当前事务。参数名称和含义相同，`p_coalesce_bytes_only` 的默认值为 1。各请求的数据逐总线字复制到待发送存储区；生产方在 `request_ready` 有效前保持请求有效、地址、长度、格式及结果数据稳定。最后一个总线字复制时，`request_valid && request_ready` 完成请求传输。`flush` 或 `request_valid` 撤销可取消正在进行的复制。事务状态、DMA 授权和输出握手的顺序与前述写回模块相同；`busy` 还覆盖请求准备与复制阶段。

![写回的最后一次数据传输及完成响应示例](../figures/conv-vector/timing/writeback-last-beat.png)

示例中 `rst_n=1`，假设已进入数据发送阶段，且所示数据为当前事务的最后一次传输。`src_wvalid` 有效而 `src_wready` 无效时，数据和掩码保持；两者同时有效的上升沿接收最后一组数据。进入响应等待状态后，`done` 与 `wr_done` 在同一周期有效。图中背压和完成等待长度仅为示例。图源及输出：[JSON5](../figures/conv-vector/timing/writeback-last-beat.json5)、[SVG](../figures/conv-vector/timing/writeback-last-beat.svg)、[HTML](../figures/conv-vector/timing/writeback-last-beat.html)。
