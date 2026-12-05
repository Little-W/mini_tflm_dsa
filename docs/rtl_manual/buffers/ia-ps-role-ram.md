# `ia_ps_role_ram`

IA 表示输入激活数据，PS 表示部分和。

同步双地址存储，端口 A 可按字节写 IA 或读 PS，端口 B 可整字写 PS 或读 IA；均受 `i_access_enable` 控制。读输出在相应端口读取或写入时更新。

参数默认值：`p_depth=128`、`p_addr_width=$clog2(p_depth)`。

![共享存储段 A 端口读取时序](../figures/buffers/role-ram-read.png)

示例假定地址 `A` 已初始化，并且无同地址并发写入。读使能撤销后，输出保持上一次读出的数据。图源：[JSON5](../figures/buffers/role-ram-read.json5)，[SVG](../figures/buffers/role-ram-read.svg)，[离线 HTML](../figures/buffers/role-ram-read.html)。

| 端口 | 方向 | 声明宽度 | 含义 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `i_access_enable` | 输入 | 1 | 允许本周期存储访问；默认 `1'b1`。 |
| `i_a_enable` | 输入 | 1 | 端口 A 的 PS 读取请求。 |
| `i_a_read_allowed` | 输入 | 1 | 允许端口 A 读取；默认 `1'b1`。 |
| `i_a_write` | 输入 | 1 | 端口 A 写入 IA 数据。 |
| `i_a_addr` | 输入 | `[p_addr_width-1:0]` | 端口 A 行地址。 |
| `i_a_data` | 输入 | `[127:0]` | 端口 A 的 IA 写数据。 |
| `i_a_mask` | 输入 | `[15:0]` | 端口 A 逐字节写掩码。 |
| `o_a_data` | 输出 | `[127:0]` | 端口 A 同步读数据。 |
| `i_b_enable` | 输入 | 1 | 端口 B 的 IA 读使能。 |
| `i_b_write` | 输入 | 1 | 端口 B 写入 PS 数据。 |
| `i_b_addr` | 输入 | `[p_addr_width-1:0]` | 端口 B 行地址。 |
| `i_b_data` | 输入 | `[127:0]` | 端口 B 的 PS 写数据。 |
| `o_b_data` | 输出 | `[127:0]` | 端口 B 同步读数据。 |
