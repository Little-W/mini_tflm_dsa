# 通用存储模块

[返回通用模块索引](../common.md)

存储模块均无复位端口，也无 ready/valid 握手。存储内容与读出寄存器的初始值未由这些模块初始化。

以下时序示例中，`A` 是有效地址，`D` 是写入数据，读写发生在 `clk` 上升沿；信号在采样边沿之前保持稳定。图中先完整写入 `D`，再从相同地址读取，最后关闭读使能以展示输出保持。

## `regfile`

![regfile 结构](../figures/common/regfile.png)

源码：`rtl/common/memory/regfile.v`。一个分段掩码写端口和可配置数量读端口。参数：`p_data_width=32` 为字宽，`p_depth=64` 为字数，`p_addr_width=(p_depth<=1)?1:$clog2(p_depth)` 为地址宽度，`p_write_unit=8` 为每个写掩码控制的位数，`p_read_ports=1` 为读端口数，`p_sync_read=1` 选择同步读，`p_ram_style="auto"` 为存储综合属性，`p_no_change_collision=0` 控制同步同址读写时保持读输出，`p_asic_force_sram=0` 允许在其他条件满足时强制选择 SRAM。数据宽度应为写入单元宽度的整数倍。

| 信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `clk` | 输入 | 1 | 上升沿工作时钟 |
| `i_wr_en` | 输入 | 1 | 写入使能 |
| `i_wr_addr` | 输入 | `p_addr_width` | 写入地址 |
| `i_wr_data` | 输入 | `p_data_width` | 写入数据 |
| `i_wr_mask` | 输入 | `p_data_width/p_write_unit` | 每个写入分段的使能 |
| `i_rd_en` | 输入 | `p_read_ports` | 同步读端口使能 |
| `i_rd_addr` | 输入 | `p_read_ports × p_addr_width` | 各读端口地址 |
| `o_rd_data` | 输出 | `p_read_ports × p_data_width` | 各读端口数据 |

上升沿在 `i_wr_en` 有效时写入掩码选中的分段。同步读取在读使能有效的上升沿采样地址并更新输出；不接受读取时保持输出。行为数组在同一边沿读写同址时读取旧数据；`p_no_change_collision=1` 时，实际发生有效分段写入的同址同步读取保持原输出，零掩码不会阻止读取。异步读取持续反映地址，`i_rd_en` 不参与控制。定义 `ASIC_SRAM` 且满足源码容量、同步读取和分段条件时使用 SRAM 实现；普通 SRAM 路径采用延迟写入及分段转发，保持读取周期。地址应处于 `0..p_depth-1`。

![regfile 同步读写时序](../figures/common/regfile_timing.png)

时序图采用 `p_sync_read=1`、读端口 0 和全有效写掩码。图源：[JSON5](../figures/common/regfile_timing.json5)；[SVG](../figures/common/regfile_timing.svg)；[离线 HTML](../figures/common/regfile_timing.html)。

## `pseudo_dual_port_ram`

![pseudo_dual_port_ram 结构](../figures/common/pseudo_dual_port_ram.png)

源码：`rtl/common/memory/pseudo_dual_port_ram.v`。参数 `DATA_WIDTH=8` 为数据宽度，`ADDR_WIDTH=6` 为地址宽度，深度为 `2^ADDR_WIDTH`。默认实例化一个同步读 `regfile`；定义 `ASIC_SRAM` 时实例化 `smic40_sram_1r1w`。

| 信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `clk` | 输入 | 1 | 上升沿工作时钟 |
| `ena` | 输入 | 1 | A 端口访问使能，与 `wea` 同时有效时写入 |
| `wea` | 输入 | 1 | A 端口写使能，与 `ena` 同时有效时写入 |
| `addra` | 输入 | `ADDR_WIDTH` | 写地址 |
| `dia` | 输入 | `DATA_WIDTH` | 写数据 |
| `enb` | 输入 | 1 | B 端口读使能 |
| `addrb` | 输入 | `ADDR_WIDTH` | 读地址 |
| `dob` | 输出 | `DATA_WIDTH` | 同步读数据 |

上升沿在 `ena && wea` 时写入，在 `enb` 时读取；读使能无效时输出保持。默认行为数组同边沿同址读写返回写入前的数据；SRAM 路径的同址行为应结合所选 SRAM 实现确认。

![pseudo_dual_port_ram 读写时序](../figures/common/pseudo_dual_port_timing.png)

图源：[JSON5](../figures/common/pseudo_dual_port_timing.json5)；[SVG](../figures/common/pseudo_dual_port_timing.svg)；[离线 HTML](../figures/common/pseudo_dual_port_timing.html)。

## `single_port_ram`

源码：`rtl/common/memory/single_port_ram.v`。`DATA_WIDTH=8` 为字宽，`ADDR_WIDTH=6` 为地址宽度，深度为 `2^ADDR_WIDTH`。

| 信号 | 方向 | 位宽 | 含义 |
|---|---|---:|---|
| `clk` | 输入 | 1 | 上升沿工作时钟 |
| `en` | 输入 | 1 | 访问使能 |
| `we` | 输入 | 1 | 写使能 |
| `addr` | 输入 | `ADDR_WIDTH` | 读写地址 |
| `di` | 输入 | `DATA_WIDTH` | 写数据 |
| `dout` | 输出 | `DATA_WIDTH` | 同步读数据 |

`en` 有效时，上升沿读取 `addr` 并更新 `dout`；`we` 同时有效时写入 `di`，读出的是写入前的数据。`en` 无效时输出保持。

![single_port_ram 读写时序](../figures/common/single_port_timing.png)

图源：[JSON5](../figures/common/single_port_timing.json5)；[SVG](../figures/common/single_port_timing.svg)；[离线 HTML](../figures/common/single_port_timing.html)。
