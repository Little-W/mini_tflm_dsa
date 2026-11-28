# `ia_channel_segment_enable`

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
