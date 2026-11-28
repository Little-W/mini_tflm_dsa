# `ps_frame_address_increment`

[返回模块索引](../ps_compact.md)

组合逻辑按参数 `p_width` 的位宽加一并自然回绕。

## 参数与端口

参数默认值：`p_width=12`。

| 端口 | 方向 | 声明位宽 | 含义 |
|---|---|---|---|
| `i_address` | 输入 | `[p_width-1:0]` | 当前行地址。 |
| `o_next` | 输出 | `[p_width-1:0]` | 递增一行并按位宽回绕后的地址。 |
