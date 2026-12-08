# 共享存储分段与访问控制辅助模块

[返回缓冲与共享存储总览](../buffers.md)

本页汇总 `rtl/npu/buffers` 下配合 `ia_ps_shared_ram` 与 `ia_ps_channel_ram` 使用的分段选择、双角色存储体、读写使能、故障检测及读数据复用子模块。

## 包含模块

- [`ia_ps_role_ram`](#ia_ps_role_ram)
- [`ia_channel_segment_enable`](#ia_channel_segment_enable)
- [`ps_channel_read_enable`](#ps_channel_read_enable)
- [`ps_channel_write_enable`](#ps_channel_write_enable)
- [`ps_channel_request_fault`](#ps_channel_request_fault)
- [`shared_ram_capacity_next`](#shared_ram_capacity_next)
- [`shared_ram_read_mux`](#shared_ram_read_mux)

## `ia_ps_role_ram`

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

## `ia_channel_segment_enable`

输入两路请求和各自分段匹配、`i_permitted`、`i_access_enabled`；第一请求优先，输出所选分段访问使能 `o_enable`。此模块为组合逻辑。

无参数。

| 端口 | 方向 | 声明宽度 | 含义 |
|---|---|---|---|
| `i_first_request` | 输入 | 1 | 第一端口请求访问当前块。 |
| `i_second_request` | 输入 | 1 | 第二端口请求访问当前块。 |
| `i_first_segment` | 输入 | 1 | 第一端口地址属于当前分段。 |
| `i_second_segment` | 输入 | 1 | 第二端口地址属于当前分段。 |
| `i_permitted` | 输入 | 1 | 端口碰撞允许访问。 |
| `i_access_enabled` | 输入 | 1 | 配置和故障状态允许访问。 |
| `o_enable` | 输出 | 1 | 根据端口优先级生成的分段访问使能。 |

## `ps_channel_read_enable`

请求、地址有效、块匹配、配置访问许可及通路许可同时有效时输出读取使能。此模块为组合逻辑。

无参数。

| 端口 | 方向 | 声明宽度 | 含义 |
|---|---|---|---|
| `i_read_request` | 输入 | 1 | PS 通道读取请求。 |
| `i_address_valid` | 输入 | 1 | 读地址位于已分配空间。 |
| `i_bank_match` | 输入 | 1 | 读地址属于当前目标块。 |
| `i_access_enabled` | 输入 | 1 | 配置和故障状态允许访问。 |
| `i_path_enable` | 输入 | 1 | 计算通路允许访问。 |
| `o_enable` | 输出 | 1 | 满足全部条件的读使能。 |

## `ps_channel_write_enable`

写请求和目标有效且不存在有效读请求与写请求的地址冲突时输出 `o_selection_eligible`；再合并访问许可得到 `o_access_eligible`。此模块为组合逻辑。

无参数。

| 端口 | 方向 | 声明宽度 | 含义 |
|---|---|---|---|
| `i_write_request` | 输入 | 1 | PS 写请求。 |
| `i_read_request` | 输入 | 1 | PS 读请求。 |
| `i_read_valid` | 输入 | 1 | 读地址位于已分配空间。 |
| `i_address_equal` | 输入 | 1 | 读写地址相同。 |
| `i_destination_valid` | 输入 | 1 | 写地址属于当前目标块的有效范围。 |
| `i_access_enabled` | 输入 | 1 | 当前配置允许访问。 |
| `o_selection_eligible` | 输出 | 1 | 已通过目标和读写冲突检查的写请求。 |
| `o_access_eligible` | 输出 | 1 | 同时满足访问许可的写请求。 |

## `ps_channel_request_fault`

汇总读写许可、各自地址有效性和同时读写同一地址的错误。此模块为组合逻辑。

无参数。

| 端口 | 方向 | 声明宽度 | 含义 |
|---|---|---|---|
| `i_read_request` | 输入 | 1 | 当前通道读请求。 |
| `i_write_request` | 输入 | 1 | 当前通道写请求。 |
| `i_read_valid` | 输入 | 1 | 读地址位于已分配空间。 |
| `i_write_valid` | 输入 | 1 | 写地址位于已分配空间。 |
| `i_address_equal` | 输入 | 1 | 读写地址相同。 |
| `i_access_enabled` | 输入 | 1 | 当前配置允许访问。 |
| `o_request_fault` | 输出 | 1 | 请求许可、地址或相同地址读写冲突故障。 |

## `shared_ram_capacity_next`

IA 表示输入激活数据，PS 表示部分和。

按配置有效性、当前故障、其他访问故障及四路读取故障生成下一故障状态；读取请求分为两组归并。此模块为组合逻辑。

无参数。

| 端口 | 方向 | 声明宽度 | 含义 |
|---|---|---|---|
| `i_access_enable` | 输入 | 1 | 顶层允许任务访问存储。 |
| `i_cfg_valid` | 输入 | 1 | 当前周期接收分配配置。 |
| `i_configuration_valid` | 输入 | 1 | 新的 IA 和 PS 空间分配合法。 |
| `i_current_fault` | 输入 | 1 | 已保存的容量或访问故障。 |
| `i_other_fault` | 输入 | 1 | IA 访问或 PS 写入故障。 |
| `i_read_request` | 输入 | `[3:0]` | 四个 PS 通道读取请求。 |
| `i_read_fault_ready` | 输入 | `[3:0]` | 对应读取请求将触发的故障条件。 |
| `o_next_fault` | 输出 | 1 | 下一时钟沿保存的故障状态。 |

## `shared_ram_read_mux`

根据 `i_select` 选择 `i_data`；5 至 16 个输入采用四路组内选择和组间选择，未使用的组内位置填零，其他输入数量采用直接索引。此模块为组合逻辑。

参数默认值：`p_width=128`、`p_inputs=7`、`p_select_width=$clog2(p_inputs)`。

| 端口 | 方向 | 声明宽度 | 含义 |
|---|---|---|---|
| `i_data` | 输入 | `[p_width-1:0] [p_inputs]` | 各物理存储体的候选读数据。 |
| `i_select` | 输入 | `[p_select_width-1:0]` | 所选存储体编号。 |
| `o_data` | 输出 | `[p_width-1:0]` | 所选读数据。 |
