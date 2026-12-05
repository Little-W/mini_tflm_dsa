# `ps_channel_request_fault`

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
