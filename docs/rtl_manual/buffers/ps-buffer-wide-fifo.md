# `ps_buffer_wide_fifo`

`partial_sum/ps_buffer_wide_fifo.sv` 按帧保存完整部分和行及实际帧长，并按帧顺序从 `ps_buffer_exact_ram` 回放。

`input_valid_i` 写入一行；`ia_l1_switch_i` 上升沿提交非空帧。`send_ia_trigger_i` 上升沿在 `replay_enable_i` 有效、存在已保存帧或同周期提交非空帧且没有正在回放的帧时启动回放。`replay_ready` 表示已保存帧存在且当前没有正在回放的帧；同周期提交并回放时可以一直保持低电平。同步读与已寄存的写地址相同时，返回已寄存的写数据。写地址及数据先寄存，再送至 RAM。`capacity_fault` 恒为零，帧数量计数达到 `FRAME_COUNT` 后不再递增，使用者应按容量安排输入。

![提交帧并立即回放](../figures/buffers/wide-fifo-immediate-replay.png)

示例从空队列开始，在上升沿 2 和 3 接收两行相同的 `A`，并在上升沿 3 同时提交帧和启动回放。图源：[JSON5](../figures/buffers/wide-fifo-immediate-replay.json5)，[SVG](../figures/buffers/wide-fifo-immediate-replay.svg)，[离线 HTML](../figures/buffers/wide-fifo-immediate-replay.html)。

参数默认值：`DEPTH=16`、`DATA_WIDTH=512`、`FRAME_COUNT=1`、`MAX_FRAME_LEN=DEPTH`。

| 端口 | 方向 | 声明宽度 | 含义 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 低有效复位。 |
| `data_in` | 输入 | `[DATA_WIDTH-1:0]` | 待写入的部分和行。 |
| `input_valid_i` | 输入 | 1 | 输入行有效。 |
| `ia_l1_switch_i` | 输入 | 1 | 分组结束并提交帧。 |
| `send_ia_trigger_i` | 输入 | 1 | 启动下一帧回放。 |
| `replay_enable_i` | 输入 | 1 | 允许回放。 |
| `data_out` | 输出 | `[DATA_WIDTH-1:0]` | 同步读出的部分和行。 |
| `capacity_fault` | 输出 | 1 | 容量故障输出；当前实现恒为零。 |
| `replay_ready` | 输出 | 1 | 已保存帧可回放。 |
