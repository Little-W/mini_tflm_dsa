# `shared_ram_capacity_next`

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
