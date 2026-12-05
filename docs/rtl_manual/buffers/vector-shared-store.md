# `vector_shared_store`

IA 表示输入激活存储端口，本模块借用该端口访问向量权重；PS 表示部分和。

![向量共享存储接口](../figures/buffers/vector-store-path.png)

图源：[vector-store-path.drawio](../figures/buffers/vector-store-path.drawio)。图中的访问检查为组合逻辑，同步读取有效位由寄存器产生。

`vector_shared_store.sv` 适配向量任务的权重和部分和请求，模块本身不例化 RAM。权重使用 IA 端口 0，宽度 128 位，逐字节写掩码为 16 位；IA 端口 1 的输出置零。512 位 PS 行拆成四个 128 位通道，读取时按相同顺序拼接。`p_fixed_ps_channels` 选择四通道使用相同行地址，或使各通道对应不同物理块偏移。

配置要求 IA 块数为 1、2、4，且保留至少四个 PS 块。读取请求被接受后，返回有效位与同步 RAM 的读取数据在同一周期输出。权重或 PS 空间发生越界或同地址读写冲突时，对应空间的相关操作不提交并记录 `o_error`。`i_flush` 清除配置、错误和返回有效状态；重新配置后才能继续访问。默认空写掩码不形成权重写请求，`p_weight_nonempty_writes` 启用时，上游必须保证写掩码非空。

`access_en` 为 `i_enable && configured && !i_cfg_valid && !i_flush && !o_error`。返回有效信号还受 `i_enable`、`!i_cfg_valid` 和 `!i_flush` 限定；权重数据及逐字节掩码连接 IA 通道 0，IA 通道 1 置零。PS 写数据按通道拆为 128 位片段。

![向量权重读取时序](../figures/buffers/vector-read.png)

示例假定配置合法、访问使能持续有效、无冲突，并且物理 RAM 在读使能的上升沿同步更新输出。图源：[JSON5](../figures/buffers/vector-read.json5)，[SVG](../figures/buffers/vector-read.svg)，[离线 HTML](../figures/buffers/vector-read.html)。

参数默认值：`p_bank_bytes=2048`、`p_total_bytes=14336`、`p_addr_width=$clog2(p_total_bytes / 16)`、`p_bank_count_width=$clog2(p_total_bytes / p_bank_bytes + 1)`、`p_fixed_ps_channels=1'b1`、`p_weight_nonempty_writes=1'b0`。

| 端口 | 方向 | 声明宽度 | 含义 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 低有效复位。 |
| `i_cfg_valid` | 输入 | 1 | 接收向量任务存储配置。 |
| `i_cfg_ia_banks` | 输入 | `[p_bank_count_width-1:0]` | 分配给权重的 IA 块数。 |
| `i_enable` | 输入 | 1 | 允许向量通路独占存储端口。 |
| `i_flush` | 输入 | 1 | 清除有效状态和错误状态。 |
| `o_idle` | 输出 | 1 | 存储访问及响应均已完成。 |
| `o_error` | 输出 | 1 | 存储分配、地址或相同地址读写故障。 |
| `i_weight_read_en` | 输入 | 1 | 请求读取权重字。 |
| `i_weight_read_addr` | 输入 | `[p_addr_width-1:0]` | 权重读地址。 |
| `o_weight_read_valid` | 输出 | 1 | 同步返回的权重有效。 |
| `o_weight_read_data` | 输出 | `[127:0]` | 返回的权重数据。 |
| `i_weight_write_en` | 输入 | 1 | 请求写入权重字。 |
| `i_weight_write_addr` | 输入 | `[p_addr_width-1:0]` | 权重写地址。 |
| `i_weight_write_data` | 输入 | `[127:0]` | 权重写数据。 |
| `i_weight_write_mask` | 输入 | `[15:0]` | 权重逐字节写掩码。 |
| `i_ps_read_en` | 输入 | 1 | 请求读取完整 PS 行。 |
| `i_ps_read_addr` | 输入 | `[p_addr_width-1:0]` | PS 行读地址。 |
| `o_ps_read_valid` | 输出 | 1 | 同步返回的 PS 行有效。 |
| `o_ps_read_data` | 输出 | `[511:0]` | 返回的 16 个 32 位部分和。 |
| `i_ps_write_en` | 输入 | 1 | 请求写入完整 PS 行。 |
| `i_ps_write_addr` | 输入 | `[p_addr_width-1:0]` | PS 行写地址。 |
| `i_ps_write_data` | 输入 | `[511:0]` | 写入的 16 个 32 位部分和。 |
| `o_ia_read_en` | 输出 | `[1:0]` | 两个 IA 通道的读使能。 |
| `o_ia_write_en` | 输出 | `[1:0]` | 两个 IA 通道的写使能。 |
| `o_ia_read_addr` | 输出 | `[p_addr_width-1:0] [2]` | IA 通道读地址。 |
| `o_ia_write_addr` | 输出 | `[p_addr_width-1:0] [2]` | IA 通道写地址。 |
| `i_ia_read_data` | 输入 | `[127:0] [2]` | IA 通道同步读数据。 |
| `o_ia_write_data` | 输出 | `[127:0] [2]` | IA 通道写数据。 |
| `o_ia_write_mask` | 输出 | `[15:0] [2]` | IA 通道逐字节写掩码。 |
| `o_ia_shared_write_data` | 输出 | `[127:0]` | 预选共享块写数据。 |
| `o_ps_read_en` | 输出 | `[3:0]` | 四个 PS 通道的读使能。 |
| `o_ps_write_en` | 输出 | `[3:0]` | 四个 PS 通道的写使能。 |
| `o_ps_read_addr` | 输出 | `[p_addr_width-1:0] [4]` | PS 通道读地址。 |
| `o_ps_write_addr` | 输出 | `[p_addr_width-1:0] [4]` | PS 通道写地址。 |
| `i_ps_read_data` | 输入 | `[127:0] [4]` | PS 通道同步读数据。 |
| `o_ps_write_data` | 输出 | `[127:0] [4]` | PS 通道写数据。 |
