# DMA 窗口队列模块


### `conv_window_queue`

源码：[conv_window_queue.sv](../../../rtl/npu/dma/window/conv_window_queue.sv)。队列按接收顺序保存窗口描述符与目标标签，并将描述符送至图像前端。

多个窗口连续处理、队列暂停及错误返回的具体时钟过程，见[窗口队列与范围读取时序用例](../timing/window-dma.md)。

![窗口响应选择](../figures/dma/window-response-flow.png)

图中展示 `rsp_valid` 与响应内容的组合选择。`failed` 为已保存的前端错误状态；错误响应使用队首标签，数据、列索引和掩码均为零。无错误时，`rsp_last`、列索引、数据及掩码来自前端。可编辑图源为 [window-response-flow.drawio](../figures/dma/window-response-flow.drawio)，另提供 [SVG](../figures/dma/window-response-flow.svg)。

控制、请求、前端和响应接口的各信号见下文的 `conv_window_queue` 逐端口表。

请求在 `req_valid && req_ready` 时进入队列；队列满时，若同一周期接收某个窗口的最后一次响应，仍可接收新请求。发送至前端的未完成窗口数受 `p_frontend_outstanding` 限制。响应在 `rsp_valid && rsp_ready && rsp_last` 时退出队首。发生前端错误时，响应置 `rsp_error` 和 `rsp_last`，数据和掩码为零；`busy` 表示队列仍有尚未完成的窗口。

![窗口的最后一次响应等待接收的时序](../figures/dma/window-response-stall.png)

图示前端已有在途窗口且没有错误时的最后一次响应。下游暂停时 `frontend_rsp_ready` 为低，前端保持响应有效、响应数据和结束标志，队列保持队首标签 `rsp_tag`；`rsp_valid && rsp_ready && rsp_last` 在上升沿成立时释放队首。图中等待周期仅为示例，实际等待时间由下游决定。可编辑源为 [window-response-stall.json5](../figures/dma/window-response-stall.json5)，另提供 [SVG](../figures/dma/window-response-stall.svg) 和[离线查看页面](../figures/dma/window-response-stall.html)。

### 窗口描述符辅助模块

以下模块均为组合逻辑，由 `conv_window_queue` 在描述符准备阶段使用，输出由队列内的寄存器采样。

| 模块及源码 | 输入、输出及行为 |
|---|---|
| [`conv_window_cols_range`](../../../rtl/npu/dma/window/conv_window_cols_range.sv) | 输入 `i_columns`；当列数在 1 到 `p_max_cols` 的闭区间内时，输出 `o_valid`。 |
| [`conv_window_cols_candidates`](../../../rtl/npu/dma/window/conv_window_cols_candidates.sv) | `i_available`、`i_multiple` 表示待发送描述符数量，`i_accept` 表示接收新项；`i_current`、`i_next`、`i_request`、`i_saved` 表示相应描述符的列数是否有效。`o_value[0]` 为当前项未发送时的候选值，`o_value[1]` 为发送后的候选值。 |
| [`conv_window_cols_select`](../../../rtl/npu/dma/window/conv_window_cols_select.sv) | `i_frontend_valid && i_frontend_ready` 时选择 `i_candidate[1]`，否则选择 `i_candidate[0]`，结果输出至 `o_value`。 |
| [`conv_window_data_enable`](../../../rtl/npu/dma/window/conv_window_data_enable.sv) | 根据 `i_available`、`i_multiple`、`i_accept`、`i_launch`、`i_failed` 形成准备字段更新使能 `o_enable`。存在可读取项且正在发送或恢复错误时更新；无可读取项且接收新项时也更新。 |
| [`conv_window_data_select`](../../../rtl/npu/dma/window/conv_window_data_select.sv) | 依据 `i_available`、`i_multiple` 和 `i_launch`，选择预读字段 `i_read` 或新请求字段 `i_request`，输出 `o_value`；字段宽度由 `p_width` 指定。 |
| [`conv_window_prepared_flag`](../../../rtl/npu/dma/window/conv_window_prepared_flag.sv) | `i_configure` 优先清除 `o_prepared`；否则根据 `i_multiple`、`i_available`、`i_accept` 和 `i_frontend_valid/ready` 形成下一周期准备标志。 |


## 逐端口参考

位宽保留 RTL 中的参数表达式；数组维度按声明列出。具体命令接收、复位和响应行为见本文件的模块说明。

### `conv_window_queue` 端口
| 端口 | 方向 | 位宽或类型 | 功能 | 时序与使用条件 |
|---|---|---|---|---|
| `clk` | input | `1 位` | 窗口队列工作时钟。 | 上升沿触发 |
| `rst_n` | input | `1 位` | 低有效异步复位。 | 低电平有效；主要状态采用异步复位 |
| `configure` | input | `1 位` | 清空窗口队列、在途计数和错误状态。 | 上升沿为 1 时清除队列、在途计数与错误状态 |
| `enable` | input | `1 位` | 允许接收窗口请求并向前端发送描述符。 | 通过组合逻辑控制是否允许接收请求和向前端发送描述符 |
| `req_valid` | input | `1 位` | 输入窗口描述符有效。 | req_valid && req_ready 时于上升沿传输 |
| `req_ready` | output | `1 位` | 窗口队列可接收输入描述符。 | req_valid && req_ready 时于上升沿传输 |
| `req_p0` | input | `[31:0]` | 窗口起始输出位置。 | req_valid && req_ready 时于上升沿传输 |
| `req_q0` | input | `[31:0]` | 窗口起始累加维度位置。 | req_valid && req_ready 时于上升沿传输 |
| `req_cols` | input | `[31:0]` | 窗口请求的输出列数。 | req_valid && req_ready 时于上升沿传输 |
| `req_tag` | input | `[TAG_W-1:0]` | 请求所属目标的标签。 | req_valid && req_ready 时于上升沿传输 |
| `rsp_valid` | output | `1 位` | 队首窗口的返回数据或错误有效。 | rsp_valid && rsp_ready 时于上升沿传输 |
| `rsp_ready` | input | `1 位` | 下游可接收当前窗口返回。 | rsp_valid && rsp_ready 时于上升沿传输 |
| `rsp_tag` | output | `[TAG_W-1:0]` | 当前返回所属请求的标签。 | rsp_valid && rsp_ready 时于上升沿传输 |
| `rsp_col` | output | `[COL_W-1:0]` | 当前返回在窗口内的列索引。 | rsp_valid && rsp_ready 时于上升沿传输 |
| `rsp_data` | output | `signed [15:0]；数组 [WINDOW_LANES]` | 当前返回各通道的有符号数据 | rsp_valid && rsp_ready 时于上升沿传输 |
| `rsp_mask` | output | `[WINDOW_LANES-1:0]` | 当前返回各通道的数据有效掩码。 | rsp_valid && rsp_ready 时于上升沿传输 |
| `rsp_last` | output | `1 位` | 当前返回为窗口最后一拍。 | rsp_valid && rsp_ready && rsp_last 时释放队首 |
| `rsp_error` | output | `1 位` | 当前窗口返回错误。 | 组合输出；rsp_valid 为 1 时表示当前响应错误 |
| `busy` | output | `1 位` | 队列中仍有尚未完成返回的窗口。 | 寄存标志；队列中存在未完成窗口时有效 |
| `frontend_valid` | output | `1 位` | 已准备的窗口描述符可发送到前端。 | frontend_valid && frontend_ready 时于上升沿传输 |
| `frontend_active` | output | `1 位` | 已有窗口在前端执行或等待最后一次响应。 | 组合输出；前端在途窗口计数非零时有效 |
| `frontend_ready` | input | `1 位` | 前端可接收当前窗口描述符。 | frontend_valid && frontend_ready 时于上升沿传输 |
| `frontend_p0` | output | `[31:0]` | 发送到前端的起始输出位置。 | frontend_valid && frontend_ready 时于上升沿传输 |
| `frontend_q0` | output | `[31:0]` | 发送到前端的累加维度起始位置。 | frontend_valid && frontend_ready 时于上升沿传输 |
| `frontend_cols` | output | `[31:0]` | 发送到前端的窗口列数。 | frontend_valid && frontend_ready 时于上升沿传输 |
| `frontend_cols_valid` | output | `1 位` | 已准备窗口的列数处于支持范围。 | 与 frontend_valid 对应的描述符字段共同使用 |
| `frontend_rsp_valid` | input | `1 位` | 前端返回数据有效。 | frontend_rsp_valid && frontend_rsp_ready 时于上升沿传输 |
| `frontend_rsp_ready` | output | `1 位` | 当前在途窗口可接收前端返回。 | frontend_rsp_valid && frontend_rsp_ready 时于上升沿传输 |
| `frontend_rsp_col` | input | `[COL_W-1:0]` | 前端返回数据在窗口内的列索引。 | frontend_rsp_valid && frontend_rsp_ready 时于上升沿传输 |
| `frontend_rsp_data` | input | `signed [15:0]；数组 [WINDOW_LANES]` | 前端返回各通道的有符号数据 | frontend_rsp_valid && frontend_rsp_ready 时于上升沿传输 |
| `frontend_rsp_mask` | input | `[WINDOW_LANES-1:0]` | 前端返回各通道的数据有效掩码。 | frontend_rsp_valid && frontend_rsp_ready 时于上升沿传输 |
| `frontend_rsp_last` | input | `1 位` | 前端返回当前窗口的最后一拍。 | frontend_rsp_valid && frontend_rsp_ready 时于上升沿传输 |
| `frontend_error` | input | `1 位` | 前端报告窗口处理错误。 | 前端错误置位失败状态；响应侧据此产生带错误及结束标志的响应 |

### `conv_window_cols_candidates` 端口
| 端口 | 方向 | 位宽或类型 | 功能 | 时序与使用条件 |
|---|---|---|---|---|
| `i_available` | input | `1 位` | 队列中存在可发送描述符 | 组合逻辑 |
| `i_multiple` | input | `1 位` | 队列中有多个可发送描述符 | 组合逻辑 |
| `i_accept` | input | `1 位` | 当前周期接收新请求 | 组合逻辑 |
| `i_request` | input | `1 位` | 指示当前输入请求的列数有效 | 组合逻辑 |
| `i_current` | input | `1 位` | 指示当前队首描述符的列数有效 | 组合逻辑 |
| `i_next` | input | `1 位` | 指示下一个描述符的列数有效 | 组合逻辑 |
| `i_saved` | input | `1 位` | 前一周期保存的列数有效标志 | 组合逻辑 |
| `o_value` | output | `[1:0]` | 分别指示两种候选情况下的列数是否有效 | 组合逻辑 |

### `conv_window_cols_range` 端口
| 端口 | 方向 | 位宽或类型 | 功能 | 时序与使用条件 |
|---|---|---|---|---|
| `i_columns` | input | `[31:0]` | 请求中的完整列数 | 组合逻辑 |
| `o_valid` | output | `1 位` | 当前比较对象有效 | 组合逻辑 |

### `conv_window_cols_select` 端口
| 端口 | 方向 | 位宽或类型 | 功能 | 时序与使用条件 |
|---|---|---|---|---|
| `i_frontend_valid` | input | `1 位` | 送往前端的描述符有效 | 组合逻辑 |
| `i_frontend_ready` | input | `1 位` | 前端允许接收描述符 | 组合逻辑 |
| `i_candidate` | input | `[1:0]` | 保持和接收两种情况下的列数有效标志 | 组合逻辑 |
| `o_value` | output | `1 位` | 指示所选候选的列数是否有效 | 组合逻辑 |

### `conv_window_data_enable` 端口
| 端口 | 方向 | 位宽或类型 | 功能 | 时序与使用条件 |
|---|---|---|---|---|
| `i_available` | input | `1 位` | 队列中存在未发送描述符 | 组合逻辑 |
| `i_multiple` | input | `1 位` | 队列中存在多个未发送描述符 | 组合逻辑 |
| `i_accept` | input | `1 位` | 本周期接收新请求 | 组合逻辑 |
| `i_launch` | input | `1 位` | 本周期发送当前已准备项 | 组合逻辑 |
| `i_failed` | input | `1 位` | 队列处于错误恢复阶段 | 组合逻辑 |
| `o_enable` | output | `1 位` | 准备字段需要更新 | 组合逻辑 |

### `conv_window_data_select` 端口
| 端口 | 方向 | 位宽或类型 | 功能 | 时序与使用条件 |
|---|---|---|---|---|
| `i_available` | input | `1 位` | 队列中存在未发送描述符 | 组合逻辑 |
| `i_multiple` | input | `1 位` | 队列中存在多个未发送描述符 | 组合逻辑 |
| `i_launch` | input | `1 位` | 本周期发送当前已准备项 | 组合逻辑 |
| `i_read` | input | `[p_width-1:0]` | 预先读取的描述符字段 | 组合逻辑 |
| `i_request` | input | `[p_width-1:0]` | 新接收请求的描述符字段 | 组合逻辑 |
| `o_value` | output | `[p_width-1:0]` | 本周期可保存的准备字段 | 组合逻辑 |

### `conv_window_prepared_flag` 端口
| 端口 | 方向 | 位宽或类型 | 功能 | 时序与使用条件 |
|---|---|---|---|---|
| `i_configure` | input | `1 位` | 当前周期接收新的任务配置 | 组合逻辑 |
| `i_multiple` | input | `1 位` | 队列中有多个可发送描述符 | 组合逻辑 |
| `i_available` | input | `1 位` | 队列中存在可发送描述符 | 组合逻辑 |
| `i_frontend_valid` | input | `1 位` | 送往前端的描述符有效 | 组合逻辑 |
| `i_frontend_ready` | input | `1 位` | 前端允许接收描述符 | 组合逻辑 |
| `i_accept` | input | `1 位` | 当前周期接收新请求 | 组合逻辑 |
| `o_prepared` | output | `1 位` | 下一周期存在已准备的描述符 | 组合逻辑 |
