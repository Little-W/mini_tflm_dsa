# `shared_ram_read_mux`

根据 `i_select` 选择 `i_data`；5 至 16 个输入采用四路组内选择和组间选择，未使用的组内位置填零，其他输入数量采用直接索引。此模块为组合逻辑。

参数默认值：`p_width=128`、`p_inputs=7`、`p_select_width=$clog2(p_inputs)`。

| 端口 | 方向 | 声明宽度 | 含义 |
|---|---|---|---|
| `i_data` | 输入 | `[p_width-1:0] [p_inputs]` | 各物理存储体的候选读数据。 |
| `i_select` | 输入 | `[p_select_width-1:0]` | 所选存储体编号。 |
| `o_data` | 输出 | `[p_width-1:0]` | 所选读数据。 |
