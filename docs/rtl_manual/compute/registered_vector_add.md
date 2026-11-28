# `registered_vector_add`

参数默认值：`p_lanes=16`。

| 端口 | 方向 | 位宽及数组 | 功能 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 低有效复位有效状态。 |
| `i_clear` | 输入 | 1 | 清除有效状态。 |
| `i_valid` | 输入 | 1 | 输入向量有效。 |
| `i_tile_done` | 输入 | 1 | 输入为分块末项。 |
| `i_lhs` | 输入 | signed 32 × `p_lanes` | 第一加数。 |
| `i_rhs` | 输入 | signed 32 × `p_lanes` | 第二加数。 |
| `o_valid` | 输出 | 1 | 输出结果有效。 |
| `o_tile_done` | 输出 | 1 | 有效结果为分块末项。 |
| `o_sum` | 输出 | signed 32 × `p_lanes` | 逐通道加法结果。 |

模块对 `p_lanes` 路 32 位输入 `i_lhs`、`i_rhs` 分别进行定宽加法。上升沿满足 `i_valid && !i_clear` 时寄存低 16 位加法及进位和高 16 位加法；寄存器输出端将低半字进位加入高半字，结果保留 32 位。`o_valid` 表示寄存后的输入有效，`o_tile_done` 与同一结果的有效标志同时有效。接口没有接收端反压。

`rst_n` 异步清除有效标志，`i_clear` 同步清除有效状态，同时组合屏蔽 `o_valid`；数据寄存器在无有效输入时保持，未被复位。仿真条件编译分支针对包含未知值的输入逐字节传播未知状态。

## 有效信号时序示例

示例中的寄存器在时钟上升沿同步采样；`i_clear` 同时组合屏蔽输出有效信号。

![向量加法有效信号时序](../figures/compute/timing/vector-add-valid.png)

时序文件：[JSON5](../figures/compute/timing/vector-add-valid.json5) · [SVG](../figures/compute/timing/vector-add-valid.svg) · [PNG](../figures/compute/timing/vector-add-valid.png) · [HTML](../figures/compute/timing/vector-add-valid.html)。
