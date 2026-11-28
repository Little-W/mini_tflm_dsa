# `conv_descriptor_address_add`

[卷积模块总览](../conv.md)

## 功能与时序

以 `p_width` 位 `i_a`、`i_b` 和 `i_carry` 计算 `p_width` 位地址 `o_sum`。

时序：组合。

## 实例层次

![conv_descriptor_address_add 实例层次](../figures/conv/hierarchy/conv_descriptor_address_add.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_address_add.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/commit/conv_descriptor_address_add.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_a` | 输入 | `[p_width-1:0]` | 已保存的地址基值 |
| `i_b` | 输入 | `[p_width-1:0]` | 本次提交的地址增量 |
| `i_carry` | 输入 | `1` | 最低位输入进位 |
| `o_sum` | 输出 | `[p_width-1:0]` | 提交阶段的完整定宽地址 |
