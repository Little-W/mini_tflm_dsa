# `ia_ps_channel_ram`

IA 表示输入激活数据，PS 表示部分和；每个物理存储块可以按配置供相应数据使用。

![固定通道共享存储](../figures/buffers/channel-ram-routing.png)

图源：[channel-ram-routing.drawio](../figures/buffers/channel-ram-routing.drawio)。图示 IA 固定块、一个共享段以及一个 PS 固定通道；共享段的实际归属由配置决定。

`ia_ps_channel_ram.sv` 提供两个 128 位 IA 通道和四个 128 位 PS 通道。`i_cfg_valid` 接收 IA 块数，支持 1、2、4，且不能超过物理 IA 最大块数；最大块数由总块数决定。配置有效、无已记录故障且当前未配置时，`i_access_enable` 允许访问。非法配置、越界、同块多读或多写以及相关同地址读写冲突会记录 `o_capacity_fault`；合法重新配置可清除已记录故障，配置周期发生的访问故障仍参与结果。PS 通道地址表示 512 位 PS 行号，每通道存储该行的 128 位片段。

IA 按块数使用地址低位交织；每块先选择编号较小的请求端口。块 0 由 `regfile u_ia_ram` 承载；其他可分配块按四个通道分段，配置决定各段供 IA 还是 PS 使用。固定 PS 区每通道例化一个 `regfile u_ram`。`XILINX_FPGA` 且 `p_allow_inactive_return_updates` 有效时，可分配段使用 `ia_ps_role_ram`；其他情况使用 `regfile`。`p_shared_write_stage`、`p_ia_nonempty_writes`、`p_paired_ia_ports` 分别影响共享写数据选择、非空写掩码假设及配对端口布局。读取返回选择在相应读取时保存。

![固定通道存储 IA 写入及读取时序](../figures/buffers/channel-ram-read.png)

示例假定复位已释放、地址 `A` 位于有效范围、其他请求均无效。配置一个 IA 块后，以全字节掩码写入 `D`，随后读取 `A`。图源：[JSON5](../figures/buffers/channel-ram-read.json5)，[SVG](../figures/buffers/channel-ram-read.svg)，[离线 HTML](../figures/buffers/channel-ram-read.html)。

参数默认值：`p_shared_write_stage=1'b0`、`p_ia_nonempty_writes=1'b0`、`p_paired_ia_ports=1'b0`、`p_allow_inactive_return_updates=1'b0`、`p_bank_bytes=8192`、`p_total_bytes=57344`、`p_addr_width=$clog2(p_total_bytes/16)`、`p_bank_count_width=$clog2(p_total_bytes/p_bank_bytes+1)`。

| 端口 | 方向 | 声明宽度 | 含义 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 低有效复位。 |
| `i_access_enable` | 输入 | 1 | 允许计算通路访问；默认 `1'b1`。 |
| `i_cfg_valid` | 输入 | 1 | 接收存储分配配置。 |
| `i_cfg_ia_banks` | 输入 | `[p_bank_count_width-1:0]` | 分配给 IA 的物理块数。 |
| `o_capacity_fault` | 输出 | 1 | 分配、越界或端口冲突故障。 |
| `i_ia_read_en` | 输入 | `[1:0]` | 两个 IA 通道的读使能。 |
| `i_ia_write_en` | 输入 | `[1:0]` | 两个 IA 通道的写使能。 |
| `i_ia_read_addr` | 输入 | `[p_addr_width-1:0] [2]` | 两个 IA 通道的读地址。 |
| `i_ia_write_addr` | 输入 | `[p_addr_width-1:0] [2]` | 两个 IA 通道的写地址。 |
| `o_ia_read_data` | 输出 | `[127:0] [2]` | 两个 IA 通道同步返回的数据。 |
| `i_ia_write_data` | 输入 | `[127:0] [2]` | 两个 IA 通道的写数据。 |
| `i_ia_shared_write_data` | 输入 | `[127:0]` | 预选共享块写数据；默认 `128'd0`。 |
| `i_ia_write_mask` | 输入 | `[15:0] [2]` | IA 通道逐字节写掩码。 |
| `i_ps_read_en` | 输入 | `[3:0]` | 四个 PS 通道的读使能。 |
| `i_ps_write_en` | 输入 | `[3:0]` | 四个 PS 通道的写使能。 |
| `i_ps_read_addr` | 输入 | `[p_addr_width-1:0] [4]` | 四个 PS 通道的读地址。 |
| `i_ps_write_addr` | 输入 | `[p_addr_width-1:0] [4]` | 四个 PS 通道的写地址。 |
| `o_ps_read_data` | 输出 | `[127:0] [4]` | 四个 PS 通道同步返回的数据。 |
| `i_ps_write_data` | 输入 | `[127:0] [4]` | 四个 PS 通道的写数据。 |
