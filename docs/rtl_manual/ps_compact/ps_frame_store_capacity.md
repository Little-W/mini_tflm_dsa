# `ps_frame_store_capacity`

[返回模块索引](../ps_compact.md)

组合逻辑分别检查实际行与预留行的结束位置是否在物理容量内，每行按四个字计算。窄配置使用两个 `parallel_prefix_add` 比较，宽配置使用 64 位运算；当前 `ps_frame_store` 没有实例化该模块。

## 参数与端口

三个参数分别指定起始行、每块字数和块数的位宽。参数默认值：`p_initial_row_width=10`、`p_bank_words_width=10`、`p_bank_count_width=4`。

| 端口 | 方向 | 声明位宽 | 含义 |
|---|---|---|---|
| `i_initial_row` | 输入 | `[p_initial_row_width-1:0]` | 当前帧占用空间的起始行位置。 |
| `i_frame_rows` | 输入 | `[31:0]` | 当前帧实际有效行数。 |
| `i_reserve_rows` | 输入 | `[31:0]` | 当前帧要求保留的行容量。 |
| `i_bank_words` | 输入 | `[p_bank_words_width-1:0]` | 每块可用的 128 位字数。 |
| `i_bank_count` | 输入 | `[p_bank_count_width-1:0]` | 分配的物理存储块数。 |
| `o_rows_fit` | 输出 | 1 | 实际行范围与预留行范围均在物理容量内。 |
