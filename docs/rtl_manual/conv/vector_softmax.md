# `vector_softmax`

Softmax 将一组输入经过指数计算后，按指数值总和归一化。INT8 表示 8 位有符号整数，Q31 表示使用 31 个小数位的定点格式。

[卷积模块总览](../conv.md)

## 功能与时序

模块以预先生成的 Q31 指数表计算 INT8 Softmax，并采用最近偶数舍入。`start` 提交长度为 `depth` 的任务，`ready` 表示可接收任务，`done` 表示全部输出已经生成，`error` 表示长度或查表读取错误。模块通过 `input_index` 和 `input_data` 读取输入，以 `lut_req_valid && lut_req_ready` 发出查表请求，通过 `lut_rsp_valid` 接收结果。`exp_we`、`exp_index`、`exp_wdata` 和 `exp_rdata` 连接外部指数值存储；`out_we`、`out_index`、`out_data` 写出归一化结果；`mul_a`、`mul_b` 和 `mul_product` 连接共享乘法器。`MULTIPLIER_LATENCY` 与 `INPUT_REGISTERED` 配置外部数据路径的时序。

## 逐信号接口

来源：`rtl/npu/conv/vector/softmax/vector_softmax.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 模块工作时钟。 |
| `rst_n` | 输入 | `1` | 低有效复位输入。 |
| `start` | 输入 | `1` | 开始当前向量的 Softmax 计算。 |
| `depth` | 输入 | `[31:0]` | 本次参与 Softmax 的有效元素数。 |
| `ready` | 输出 | `1` | 能够接收新的 Softmax 任务。 |
| `done` | 输出 | `1` | 本次 Softmax 的全部输出已生成。 |
| `error` | 输出 | `[1:0]` | 当前任务发生长度或查表读取错误。 |
| `input_index` | 输出 | `[IW-1:0]` | 当前需要读取的输入元素索引。 |
| `input_data` | 输入 | `[7:0]` | 所选输入元素的有符号八位数值。 |
| `lut_req_valid` | 输出 | `1` | 指数近似查表请求有效。 |
| `lut_req_ready` | 输入 | `1` | 查表读取逻辑能够接收当前请求。 |
| `lut_index` | 输出 | `[7:0]` | 指数近似表的读取索引。 |
| `lut_rsp_valid` | 输入 | `1` | 指数近似表返回数据有效。 |
| `lut_rsp_data` | 输入 | `[31:0]` | 指数近似表返回的数值。 |
| `lut_rsp_error` | 输入 | `1` | 指数近似表读取发生错误。 |
| `exp_we` | 输出 | `1` | 使能写入当前元素的指数近似值。 |
| `exp_index` | 输出 | `[IW-1:0]` | 指数值缓存的当前读写索引。 |
| `exp_wdata` | 输出 | `[31:0]` | 待写入缓存的指数近似值。 |
| `exp_rdata` | 输入 | `[31:0]` | 指数值缓存返回的数据。 |
| `out_we` | 输出 | `1` | 当前归一化结果的写入使能。 |
| `out_index` | 输出 | `[IW-1:0]` | 当前归一化结果的元素索引。 |
| `out_data` | 输出 | `[7:0]` | 当前元素的八位 Softmax 输出。 |
| `mul_a` | 输出 | `[31:0]` | 共享乘法器的第一个有符号操作数。 |
| `mul_b` | 输出 | `[31:0]` | 共享乘法器的第二个有符号操作数。 |
| `mul_product` | 输入 | `[63:0]` | 共享乘法器返回的完整有符号乘积。 |
