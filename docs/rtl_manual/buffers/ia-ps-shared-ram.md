# `ia_ps_shared_ram`

IA 表示输入激活数据，PS 表示部分和；两类数据按配置分配物理存储块。

![共享存储块仲裁](../figures/buffers/shared-ram-routing.png)

图源：[shared-ram-routing.drawio](../figures/buffers/shared-ram-routing.drawio)。图中仲裁和条件检查为组合逻辑，物理存储及返回块号在上升沿更新。

`ia_ps_shared_ram.sv` 默认配置为 7 个每块 2048 字节的物理块，每块提供同步读和按字节掩码写。`cfg_valid` 与 `cfg_ia_banks` 配置 IA 分配，允许 1、2、4 且必须小于总块数；其余块属于 PS。两路 IA 和四路 PS 分别提供读写使能、地址及 128 位数据，IA 写入另有 16 位字节掩码。`capacity_fault` 记录非法配置、越界、同块多请求和同地址读写冲突；块内按请求编号优先选择，同地址冲突时禁止写入。IA 低地址位选择交织块；PS 地址根据 IA 块数对应后续物理块。返回选择在读取时保存，PS 返回经 `shared_ram_read_mux u_return`。每块例化 `regfile u_ram`，定义 `ASIC_SRAM` 时改为 `smic40_sram_1r1w u_ram`。

IA 读写同地址且写掩码非零时形成同地址冲突；写掩码全零不构成此类冲突，也不会更新存储数据。PS 写入使用全有效掩码。

![共享存储 IA 写入及读取时序](../figures/buffers/shared-ram-read.png)

示例假定复位已释放、地址 `A` 位于有效范围、其他请求均无效。配置一个 IA 块后，以全字节掩码写入 `D`，随后读取 `A`。图源：[JSON5](../figures/buffers/shared-ram-read.json5)，[SVG](../figures/buffers/shared-ram-read.svg)，[离线 HTML](../figures/buffers/shared-ram-read.html)。

参数默认值：`BANK_BYTES=2048`、`TOTAL_BYTES=14336`、`IA_ADDR_BITS=$clog2(TOTAL_BYTES/16)`、`PS_ADDR_BITS=$clog2(TOTAL_BYTES/16)`、`BANK_COUNT_BITS=$clog2(TOTAL_BYTES/BANK_BYTES+1)`。

| 端口 | 方向 | 声明宽度 | 含义 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 低有效复位。 |
| `cfg_valid` | 输入 | 1 | 接收存储分配配置。 |
| `cfg_ia_banks` | 输入 | `[BANK_COUNT_BITS-1:0]` | 分配给 IA 的物理块数。 |
| `capacity_fault` | 输出 | 1 | 分配、越界或端口冲突故障。 |
| `ia_read_en` | 输入 | `[1:0]` | 两个 IA 通道的读使能。 |
| `ia_write_en` | 输入 | `[1:0]` | 两个 IA 通道的写使能。 |
| `ia_read_addr` | 输入 | `[IA_ADDR_BITS-1:0] [0:1]` | IA 通道读地址。 |
| `ia_write_addr` | 输入 | `[IA_ADDR_BITS-1:0] [0:1]` | IA 通道写地址。 |
| `ia_read_data` | 输出 | `[127:0] [0:1]` | IA 通道同步读数据。 |
| `ia_write_data` | 输入 | `[127:0] [0:1]` | IA 通道写数据。 |
| `ia_write_mask` | 输入 | `[15:0] [0:1]` | IA 通道逐字节写掩码。 |
| `ps_read_en` | 输入 | `[3:0]` | 四个 PS 通道的读使能。 |
| `ps_write_en` | 输入 | `[3:0]` | 四个 PS 通道的写使能。 |
| `ps_read_addr` | 输入 | `[PS_ADDR_BITS-1:0] [0:3]` | PS 通道读地址。 |
| `ps_write_addr` | 输入 | `[PS_ADDR_BITS-1:0] [0:3]` | PS 通道写地址。 |
| `ps_read_data` | 输出 | `[127:0] [0:3]` | PS 通道同步读数据。 |
| `ps_write_data` | 输入 | `[127:0] [0:3]` | PS 通道写数据。 |
