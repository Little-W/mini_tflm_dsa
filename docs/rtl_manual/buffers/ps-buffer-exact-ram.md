# `ps_buffer_exact_ram`

`partial_sum/ps_buffer_exact_ram.sv` 是精确深度的同步单写单读存储包装：`ena && wea` 写 `addra`，`enb` 读 `addrb`，结果从 `dob` 返回。定义 `ASIC_SRAM` 时例化 `smic40_sram_1r1w u_sram`，否则例化 `regfile u_storage`；写入覆盖整个数据字。地址回绕由外层负责。

![精确深度存储写入及读取时序](../figures/buffers/exact-ram-read.png)

示例先写入地址 `A`，随后读取该地址；读写不在同一时钟沿发生。图源：[JSON5](../figures/buffers/exact-ram-read.json5)，[SVG](../figures/buffers/exact-ram-read.svg)，[离线 HTML](../figures/buffers/exact-ram-read.html)。

参数默认值：`DEPTH=16`、`DATA_WIDTH=512`、`ADDR_WIDTH=$clog2(DEPTH)`。

| 端口 | 方向 | 声明宽度 | 含义 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `ena` | 输入 | 1 | 写端口总使能。 |
| `enb` | 输入 | 1 | 同步读端口使能。 |
| `wea` | 输入 | 1 | 写数据更新使能。 |
| `addra` | 输入 | `[ADDR_WIDTH-1:0]` | 写地址。 |
| `addrb` | 输入 | `[ADDR_WIDTH-1:0]` | 读地址。 |
| `dia` | 输入 | `[DATA_WIDTH-1:0]` | 写数据。 |
| `dob` | 输出 | `[DATA_WIDTH-1:0]` | 同步读数据。 |
