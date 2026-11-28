# `ps_frame_prepare_enable`

[返回模块索引](../ps_compact.md)

组合逻辑在请求具备资格，且命令槽为空或控制完成并且数据空闲时有效。

## 端口声明

此模块没有参数。

| 端口 | 方向 | 声明位宽 | 含义 |
|---|---|---|---|
| `i_request_qualified` | 输入 | 1 | 已保存请求合法且容量足够。 |
| `i_command_present` | 输入 | 1 | 命令槽已保存帧命令。 |
| `i_control_complete` | 输入 | 1 | 当前帧控制状态满足完成条件。 |
| `i_data_idle` | 输入 | 1 | 同步读取和返回队列空闲。 |
| `o_eligible` | 输出 | 1 | 当前周期可以准备已保存的新帧。 |
