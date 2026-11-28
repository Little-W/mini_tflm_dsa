# `conv_word_address_match`

[卷积模块总览](../conv.md)

## 功能与时序

分别计算正常步进和回绕步进后的字地址，依据 `i_wrap` 选择结果并与 `i_target` 比较，输出 `o_equal`。

时序：组合逻辑。

## 实例层次

![conv_word_address_match 实例层次](../figures/conv/hierarchy/conv_word_address_match.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_word_address_match.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/geometry/conv_word_address_match.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_base` | 输入 | `[31:0]` | 当前读取位置的完整字节基址 |
| `i_delta` | 输入 | `[1:0] [31:0]` | 正常推进与回绕推进的两个字节位移 |
| `i_wrap` | 输入 | `1` | 当前推进使用回绕位移 |
| `i_target` | 输入 | `[31:p_word_shift]` | 待匹配数据字的保存标签 |
| `o_equal` | 输出 | `1` | 推进后的字节地址属于目标数据字 |
