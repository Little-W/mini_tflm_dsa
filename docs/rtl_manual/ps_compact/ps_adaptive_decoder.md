# `ps_adaptive_decoder`

[返回模块索引](../ps_compact.md)

输入为 `clk`、`rst_n`、`start`、`row_first`、3 位 `opcode` 和 512 位 `packet`；输出为 `busy`、`done`、`fault` 和 512 位 `row_data`。模块分四组解析每组四个元素，经四级有效寄存器后恢复输出。复制格式使用上一成功解码行；差值格式将恢复的差值逐元素加到上一成功行。成功时更新上一行，错误时输出全零并置位 `fault`；`done` 与结果同步，`busy` 为流水线有效位或 `done` 的逻辑或。

检查包括首行禁止复制和差值、差值参数及掩码或跨度范围、编码边界、一元码终止位、稀疏非零值及宽度、有效包范围内的填充位。对于依赖上一行的连续请求，调用方应依据上一行更新时序安排启动。

## 原始行解码时序

示例中复位已经释放，仅在一个时钟周期提交新帧首行，`opcode=3` 表示 32 位原始值，输入包为有效数据；寄存器在时钟上升沿采样。`valid[0]` 至 `valid[3]` 为内部流水线状态，`done` 指示结果完成。

![原始行解码时序](../figures/ps_compact/decoder-raw-timing.png)

时序文件：[JSON5](../figures/ps_compact/decoder-raw-timing.json5) · [SVG](../figures/ps_compact/decoder-raw-timing.svg) · [PNG](../figures/ps_compact/decoder-raw-timing.png) · [HTML](../figures/ps_compact/decoder-raw-timing.html)。

## 端口声明

此模块没有参数。

| 端口 | 方向 | 声明位宽 | 含义 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 低有效复位。 |
| `start` | 输入 | 1 | 接收当前数据包并启动解码。 |
| `row_first` | 输入 | 1 | 标记新帧首行。 |
| `opcode` | 输入 | `[2:0]` | 数据包的编码格式编号。 |
| `packet` | 输入 | `[511:0]` | 待解码的完整数据包。 |
| `busy` | 输出 | 1 | 解码流水线或完成输出处于有效状态。 |
| `done` | 输出 | 1 | 当前行解码完成。 |
| `fault` | 输出 | 1 | 数据包编码格式或恢复数值不合法。 |
| `row_data` | 输出 | `[511:0]` | 恢复的 16 个 32 位部分和元素。 |
