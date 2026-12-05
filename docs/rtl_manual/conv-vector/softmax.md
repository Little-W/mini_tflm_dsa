# 向量 Softmax

Softmax 将一组输入经过指数计算后，按指数值总和归一化。INT8 表示 8 位有符号整数，Q31 表示使用 31 个小数位的定点格式。

### `vector_softmax_accumulator`

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 提供累计流水时钟。 |
| `rst_n` | 输入 | 1 | 提供低有效复位。 |
| `i_clear` | 输入 | 1 | 清除累计值和待处理标志。 |
| `i_vld` | 输入 | 1 | 指示当前指数值及舍入增量有效。 |
| `i_value` | 输入 | 20 | 提供待累加指数近似值。 |
| `i_increment` | 输入 | 1 | 提供待累加值的舍入增量。 |
| `o_sum` | 输出 | 32 | 输出累计指数和。 |

`clk` 为时钟，`rst_n` 为低有效复位，`i_clear` 清除累计值和待处理标志；`i_vld` 表示 `i_value[19:0]` 及一位 `i_increment` 有效，`o_sum[31:0]` 为累计结果。有效输入在上升沿保存，下一上升沿加入累计值，连续输入可逐周期接收。累计结果按 32 位回绕。待处理标志异步复位；累计寄存器在时钟上升沿响应复位或 `i_clear`。

### `vector_softmax`

![指数累加器的数据与控制端口](../figures/conv-vector/softmax-sum-ports.png)

图源：[softmax-sum-ports.drawio](../figures/conv-vector/softmax-sum-ports.drawio)；[SVG](../figures/conv-vector/softmax-sum-ports.svg)。图中省略公共时钟与复位连接；另一直接实例 `u_estimate_add` 使用 `parallel_prefix_add` 生成倒数估计结果。

![Softmax 任务接收](../figures/conv-vector/softmax-start-flow.png)

图源：[softmax-start-flow.drawio](../figures/conv-vector/softmax-start-flow.drawio)；[SVG](../figures/conv-vector/softmax-start-flow.svg)。`depth` 有效范围为 1 至 `MAX_DEPTH`；接收任务的上升沿同时保存长度、初始化 `index` 和 `maximum` 并清除指数累加器。

![Softmax 最大值扫描](../figures/conv-vector/softmax-max-scan.png)

图源：[softmax-max-scan.drawio](../figures/conv-vector/softmax-max-scan.drawio)；[SVG](../figures/conv-vector/softmax-max-scan.svg)。`INPUT_REGISTERED` 有效时，每项先经过 `MAX_READ`。`FIND_MAX` 在同一上升沿完成最大值更新及索引推进或复位，最后一项继续下图的查表流程。

![Softmax 查表请求](../figures/conv-vector/softmax-lut-request.png)

图源：[softmax-lut-request.drawio](../figures/conv-vector/softmax-lut-request.drawio)；[SVG](../figures/conv-vector/softmax-lut-request.svg)。`INPUT_REGISTERED` 有效时先经过 `LUT_READ`；`LUT_REQUEST` 持续给出 `lut_req_valid`，在 `lut_req_ready` 有效时转入等待响应状态。

![Softmax 查表响应及循环](../figures/conv-vector/softmax-lut-response.png)

图源：[softmax-lut-response.drawio](../figures/conv-vector/softmax-lut-response.drawio)；[SVG](../figures/conv-vector/softmax-lut-response.svg)。响应错误或 `lut_rsp_data[31]` 有效时转入 `FINISH`。其余响应在同一周期产生 `exp_we` 和 `sum_i_vld`，缓存指数并提交累加；有后续元素时返回上图的“查表当前项”。最后一项经过 `LUT_DRAIN` 完成末项累加，再进入 `NORMALIZE`。

![指数和归一化与倒数初值](../figures/conv-vector/softmax-normalize-flow.png)

图源：[softmax-normalize-flow.drawio](../figures/conv-vector/softmax-normalize-flow.drawio)；[SVG](../figures/conv-vector/softmax-normalize-flow.svg)。`normalization_invalid = sum[31] || !(|sum[30:19])`；有效时 `NORMALIZE_COMMIT` 保存分母、结果移位量并将迭代计数置零。`RECIP_INIT_WAIT` 的上升沿保存初始 `estimate` 并进入 `RECIP_ERROR`。

![倒数乘法及等待](../figures/conv-vector/softmax-recip-multiply.png)

图源：[softmax-recip-multiply.drawio](../figures/conv-vector/softmax-recip-multiply.drawio)；[SVG](../figures/conv-vector/softmax-recip-multiply.svg)。该子流程适用于 `RECIP_INIT`、`RECIP_ERROR`、`RECIP_UPDATE`。乘法延迟由 `MULTIPLIER_LATENCY` 指定；`RECIP_ROUND` 保存舍入结果并转至相应的 `reciprocal_return` 状态。

![倒数迭代](../figures/conv-vector/softmax-recip-iterate.png)

图源：[softmax-recip-iterate.drawio](../figures/conv-vector/softmax-recip-iterate.drawio)；[SVG](../figures/conv-vector/softmax-recip-iterate.svg)。`RECIP_ERROR_WAIT` 和 `RECIP_UPDATE_WAIT` 分别在各自的上升沿保存 `residual` 和 `estimate` 并转入下一状态。`iteration` 从 0 开始，完成编号为 0、1、2 的三轮更新后进入 `RECIP_SCALE`。

![Softmax 输出乘法](../figures/conv-vector/softmax-output-multiply.png)

图源：[softmax-output-multiply.drawio](../figures/conv-vector/softmax-output-multiply.drawio)；[SVG](../figures/conv-vector/softmax-output-multiply.svg)。乘法延迟为零时，从 `OUTPUT_MULT` 进入 `OUTPUT_STORE` 的上升沿保存 `output_shift_base_q`；使用延迟乘法时，等待计数减至 1 后保存该值并进入 `OUTPUT_STORE`。

![Softmax 结果写入与完成](../figures/conv-vector/softmax-output-store.png)

图源：[softmax-output-store.drawio](../figures/conv-vector/softmax-output-store.drawio)；[SVG](../figures/conv-vector/softmax-output-store.svg)。`out_we` 在 `OUTPUT_STORE` 有效；写入最后一项后进入 `FINISH`，此时 `done` 有效，下一上升沿返回 `IDLE`。

| 信号 | 方向 | 位宽 | 作用 |
|---|---|---|---|
| `clk` | 输入 | 1 | 提供 Softmax 工作时钟。 |
| `rst_n` | 输入 | 1 | 提供低有效异步复位。 |
| `start` | 输入 | 1 | 启动一次向量计算。 |
| `depth` | 输入 | 32 | 指定参与计算的元素数量。 |
| `ready` | 输出 | 1 | 指示可接收新任务。 |
| `done` | 输出 | 1 | 指示本次计算已完成。 |
| `error` | 输出 | 2 | 报告长度、归一化或查表错误。 |
| `input_index` | 输出 | `IW` | 选择待读取输入元素。 |
| `input_data` | 输入 | 有符号 8 位 | 提供所选输入元素。 |
| `lut_req_valid` | 输出 | 1 | 指示指数查表请求有效。 |
| `lut_req_ready` | 输入 | 1 | 指示查表请求可接收。 |
| `lut_index` | 输出 | 8 | 指定指数近似表索引。 |
| `lut_rsp_valid` | 输入 | 1 | 指示指数查表响应有效。 |
| `lut_rsp_data` | 输入 | 32 | 提供指数近似表返回值。 |
| `lut_rsp_error` | 输入 | 1 | 报告指数查表读取错误。 |
| `exp_we` | 输出 | 1 | 使能写入指数缓存。 |
| `exp_index` | 输出 | `IW` | 指定指数缓存的当前索引。 |
| `exp_wdata` | 输出 | 有符号 32 位 | 提供待写指数近似值。 |
| `exp_rdata` | 输入 | 有符号 32 位 | 提供指数缓存读取值。 |
| `out_we` | 输出 | 1 | 使能写出归一化结果。 |
| `out_index` | 输出 | `IW` | 指定结果元素索引。 |
| `out_data` | 输出 | 有符号 8 位 | 提供归一化输出元素。 |
| `mul_a` | 输出 | 有符号 32 位 | 提供共享乘法器第一操作数。 |
| `mul_b` | 输出 | 有符号 32 位 | 提供共享乘法器第二操作数。 |
| `mul_product` | 输入 | 有符号 64 位 | 提供共享乘法器返回的完整乘积。 |

该模块对 INT8 向量查找 Q31 指数近似值，累计、计算倒数并输出归一化的 INT8 结果。`clk`、`rst_n` 为时钟和低有效异步复位；`start`、`depth` 提交任务，`ready` 表示空闲，`done` 在完成状态有效，`error[1:0]` 返回错误分类。`input_index` 选择输入元素，`input_data` 返回有符号八位值。`lut_req_valid`、`lut_req_ready` 和 `lut_index` 构成查表请求；`lut_rsp_valid`、`lut_rsp_data`、`lut_rsp_error` 提供响应。`exp_we`、`exp_index`、`exp_wdata`、`exp_rdata` 连接指数缓存；`out_we`、`out_index`、`out_data` 写出结果；`mul_a`、`mul_b` 和 `mul_product` 连接共享有符号乘法器。

空闲时接收 `start`，首先逐元素查找最大值，再以最大值与当前输入之差发出查表请求。每次请求在 `lut_req_valid && lut_req_ready` 时接收，模块等待 `lut_rsp_valid` 后才处理下一项。最后一项的累计完成后执行归一化、倒数迭代和逐元素输出。`depth` 为零或超过 `MAX_DEPTH`，以及累计值不满足归一化范围时，错误编码为 `2'b01`；查表错误或返回值最高位为 1 时为 `2'b10`。`INPUT_REGISTERED` 为同步输入读取插入读取状态，`MULTIPLIER_LATENCY` 指定共享乘法器等待周期；`IW` 控制索引宽度。输出写使能没有对应的反压信号。

![Softmax 查表请求与成功响应示例](../figures/conv-vector/timing/softmax-lut.png)

示例中 `rst_n=1`，请求在 `lut_req_valid && lut_req_ready` 的上升沿被接收；响应没有错误且 `lut_rsp_data[31]=0`，因此 `exp_we` 与有效响应在同一周期有效。响应接口没有 `ready`；图中的请求及响应等待长度仅为示例。图源及输出：[JSON5](../figures/conv-vector/timing/softmax-lut.json5)、[SVG](../figures/conv-vector/timing/softmax-lut.svg)、[HTML](../figures/conv-vector/timing/softmax-lut.html)。
