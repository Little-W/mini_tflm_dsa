# 窗口队列与范围读取时序实例

本节记录两个 RTL 模块的三组定向仿真。表中编号与图中 `clk` 上升沿编号一致；每行的输入和组合输出取自对应上升沿之前，寄存状态取自该上升沿之后。图中每个周期分成上升沿前、上升沿后两个部分，分别对应仿真记录的 `ROW` 和 `AFTER`；输入在测试的下降沿改变，输出依据各自的实际记录显示。阴影区域表示该接口的数据未被标记为有效，并不指定其电平。实际等待时间由接口两端决定，图中的等待周期仅为测试输入。

测试入口为 [run.sh](../../../verif/environment/cases/timing_examples/window_dma/run.sh)，使用 Verilator `-O0 --binary --timing --assert` 编译并运行。测试保存上升沿之前的 `ROW`、上升沿之后的完整信号记录 `AFTER` 和内部状态记录 `POST`，结果文件中的 `PASS` 表示测试中的检查条件全部成立。窗口队列的 `POST` 依次记录编号、队列项目数、前端处理数量、响应标签及 `busy`；范围读取的 `POST` 依次记录编号、内部状态、当前地址、`busy` 及 `req_ready`。图源由 [make_wave.py](../../../verif/environment/cases/timing_examples/window_dma/make_wave.py) 根据两组信号记录生成；[check_wave.py](../../../verif/environment/cases/timing_examples/window_dma/check_wave.py) 逐项比较图中边沿前后的信号值，并核对 `AFTER` 与 `POST` 中共同记录的状态。

## 队列已满时释放窗口并接收新请求

源码为 [conv_window_queue.sv](../../../rtl/npu/dma/window/conv_window_queue.sv)，测试为 [window_tb.sv](../../../verif/environment/cases/timing_examples/window_dma/window_tb.sv)，逐周期记录为 [window-normal.log](../../../build/timing_examples/window_dma/window-normal.log)。队列深度为 2，前端最多处理一个窗口；已释放复位且 `enable=1`。窗口 A、B、C 的标签分别为 1、2、3，前端始终允许接收描述符。测试中每个窗口返回一组有效数据，`frontend_rsp_last=1`，`rsp_mask=4'hf`。

| 编号 | 上升沿之前 | 上升沿之后 |
|---:|---|---|
| 1 | `req_valid=1`、`req_ready=1`，输入标签为 1。 | 队列项目数为 1，队首标签为 1。 |
| 2 | 输入标签为 2，A 的描述符通过 `frontend_valid && frontend_ready` 送出。 | 队列项目数为 2，前端处理数量为 1。 |
| 4、5 | 队列已满；C 保持请求，`req_ready=0`。A 的 `rsp_valid=1`、`rsp_ready=0`，标签保持 1，`rsp_data[0]=16'h1100`。 | 队列项目数保持为 2，队首标签保持 1。 |
| 6 | A 的响应被接收；C 的 `req_valid && req_ready` 与 B 的描述符发送均成立。 | 队列项目数仍为 2，队首标签变为 2，前端处理数量为 1。 |
| 7 | 接收 B 的响应，`rsp_data[0]=16'h2200`；C 的描述符被前端接收。 | 队列项目数为 1，队首标签变为 3。 |
| 8 | 接收 C 的响应，`rsp_data[0]=16'h3300`。 | 队列项目数和前端处理数量均为 0，`busy=0`。 |

下列两幅图取自同一完整时序图，分别展示编号 0 至 6 和编号 4 至 9；编号 4 至 6 在两幅图中均可查看。

![窗口排队与响应暂停，编号 0 至 6](../figures/timing/window-queue-pressure-early.png)

![窗口排队与响应暂停，编号 4 至 9](../figures/timing/window-queue-pressure-late.png)

[完整时序图](../figures/timing/window-queue-pressure.png) · [可编辑时序源](../figures/timing/window-queue-pressure.json5) · [SVG](../figures/timing/window-queue-pressure.svg) · [离线查看页面](../figures/timing/window-queue-pressure.html)。A 的响应暂停期间，前端输入保持有效并保持数据不变；上升沿 6 同时接收 A 的响应和 C 的请求。该边沿后队首标签立即变为 2，测试前端到随后的下降沿才把数据从 `16'h1100` 更换为 `16'h2200`；上升沿 7 接收 B 的数据。

## 前端错误后的有序响应

本例使用同一 [窗口队列测试](../../../verif/environment/cases/timing_examples/window_dma/window_tb.sv) 的 `+error` 选项；逐周期记录为 [window-error.log](../../../build/timing_examples/window_dma/window-error.log)。队列深度为 2，A、B 的标签分别为 1、2；A 已发送至前端，B 在队列中等待。测试将 `frontend_error` 置为 1，并先暂停响应接收。

| 编号 | 上升沿之前 | 上升沿之后 |
|---:|---|---|
| 1、2 | 依次接收 A、B；编号 2 还将 A 的描述符送至前端。 | 队列项目数依次变为 1、2。 |
| 4 | `frontend_error=1`，`rsp_valid=1`、`rsp_ready=0`；错误响应标签为 1，`rsp_error=1`、`rsp_last=1`，数据和掩码均为 0。 | 队列项目数保持为 2，错误状态被保存。 |
| 5 | `rsp_ready=1`，接收标签为 1 的错误响应。 | 队列项目数变为 1，队首标签变为 2。 |
| 6 | 接收标签为 2 的错误响应，`rsp_error=1`、`rsp_last=1`。 | 队列项目数变为 0，`busy=0`。 |

![前端错误后的响应顺序](../figures/timing/window-error-order.png)

[可编辑时序源](../figures/timing/window-error-order.json5) · [SVG](../figures/timing/window-error-order.svg) · [离线查看页面](../figures/timing/window-error-order.html)。错误响应按已接收请求的顺序返回；输出暂停期间，队首不会被释放。该测试在编号 4 至 6 保持 `frontend_error=1`。错误响应全部返回后，`busy=0`，内部错误标志仍保留；撤销 `frontend_error` 并完成重新配置或复位后，队列恢复接收请求。

## 跨越 4 KiB 页边界的范围读取

源码为 [conv_axi_span_reader.sv](../../../rtl/npu/conv/axi_read/conv_axi_span_reader.sv)，测试为 [span_tb.sv](../../../verif/environment/cases/timing_examples/window_dma/span_tb.sv)，逐周期记录为 [span-page.log](../../../build/timing_examples/window_dma/span-page.log)。本例 `BUS_WIDTH=64`、`MAX_REQUEST_BYTES=16`，请求地址为 `32'h00000ff8`、长度为 16 字节。测试使 `arready=1`、`rsp_ready=1`，两次外部读取均返回正常状态。

图中的地址及 `rsp_strb` 按十六进制显示；`arlen=0` 表示该突发只传输一次，`arsize=3` 表示每次传输 8 字节。

| 编号 | 上升沿之前 | 上升沿之后 |
|---:|---|---|
| 1 | `req_valid && req_ready` 成立，接收地址 `0x00000ff8` 和长度 16。 | 模块进入地址发送状态，`busy=1`。 |
| 2 | 接收 `araddr=0x00000ff8`、`arlen=0`、`arsize=3` 的读取地址。 | 模块等待该突发的数据。 |
| 3 | 接收数据 `0x0123456789abcdef`；`rlast=1`、`rsp_word_addr=0x00000ff8`、`rsp_strb=0xff`、`rsp_last=0`。 | 当前地址更新为 `0x00001000`，模块准备下一次读取。 |
| 5 | 接收 `araddr=0x00001000`、`arlen=0`、`arsize=3` 的读取地址。 | 模块等待第二个突发的数据。 |
| 6 | 接收数据 `0xfedcba9876543210`；`rlast=1`、`rsp_word_addr=0x00001000`、`rsp_strb=0xff`、`rsp_last=1`。 | 当前地址更新为 `0x00001008`，`busy=0`。 |

![跨越 4 KiB 页边界的读取](../figures/timing/span-cross-page.png)

[可编辑时序源](../figures/timing/span-cross-page.json5) · [SVG](../figures/timing/span-cross-page.svg) · [离线查看页面](../figures/timing/span-cross-page.html)。每次读取均只传输一组 8 字节数据，因此两个 AXI 突发的 `rlast` 均为 1；`rsp_last` 只在整个 16 字节范围的最后一次响应中为 1。地址和响应的等待周期可随外部接口状态变化。
