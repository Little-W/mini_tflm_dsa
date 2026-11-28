# `ps_adaptive_encoder`

[返回模块索引](../ps_compact.md)

输入为 `clk`、`rst_n`、`start`、`row_first`、`force_raw` 和 512 位 `row_data`；输出为 `busy`、`done`、3 位 `opcode`、3 位 `words` 和 512 位 `packet`。`start` 边沿保存当前行并更新上一行；流水线计算每个元素的定宽差值和折叠值，选择格式与位置，再分四组打包。输入采样后经过三级有效寄存器，`done` 与结果寄存器更新同时有效；`busy` 为流水线有效位或 `done` 的逻辑或。

| `opcode` | 格式 | `words` |
|---:|---|---:|
| 0 | 与上一行相同，复制上一行 | 0 |
| 1 | 16 个有符号 16 位字面值 | 2 |
| 2 | 16 个有符号 24 位字面值 | 3 |
| 3 | 16 个 32 位原始值 | 4 |
| 4–6 | 相对上一行的折叠差值，分别使用 1–3 个 128 位字 | 1–3 |
| 7 | 独立稀疏行，16 位非零掩码、2 位字节宽度和非零值 | 1 |

差值格式的低 5 位为参数 `k`，第 5 位选择连续跨度或掩码；跨度格式随后给出起始元素及长度减一，掩码格式随后给出 16 位掩码。每个选中元素以商的一元编码和 `k` 位余数表示。首行不使用复制或差值格式；稀疏行能装入一个字且当前选择不是复制时优先使用。`force_raw` 或编译宏 `PS_FORCE_RAW`、`GEMMORA_PS_FORCE_RAW` 强制原始格式。

## 原始行编码时序

示例中复位已经释放，仅在一个时钟周期提交新帧首行，并置位 `force_raw`；寄存器在时钟上升沿采样。`valid[0]` 至 `valid[2]` 为内部流水线状态，`busy` 在流水线或 `done` 有效期间保持有效。

![原始行编码时序](../figures/ps_compact/encoder-raw-timing.png)

时序文件：[JSON5](../figures/ps_compact/encoder-raw-timing.json5) · [SVG](../figures/ps_compact/encoder-raw-timing.svg) · [PNG](../figures/ps_compact/encoder-raw-timing.png) · [HTML](../figures/ps_compact/encoder-raw-timing.html)。

## 端口声明

此模块没有参数。

| 端口 | 方向 | 声明位宽 | 含义 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 低有效复位。 |
| `start` | 输入 | 1 | 接收当前行并启动编码。 |
| `row_first` | 输入 | 1 | 标记新帧首行。 |
| `force_raw` | 输入 | 1 | 强制使用原始 32 位元素编码。 |
| `row_data` | 输入 | `[511:0]` | 待编码的 16 个 32 位部分和元素。 |
| `busy` | 输出 | 1 | 编码流水线或完成输出处于有效状态。 |
| `done` | 输出 | 1 | 当前行编码完成。 |
| `opcode` | 输出 | `[2:0]` | 所选编码格式编号。 |
| `words` | 输出 | `[2:0]` | 编码占用的 128 位字数。 |
| `packet` | 输出 | `[511:0]` | 编码生成的完整数据包。 |
