# `ps_channel_write_enable`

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
