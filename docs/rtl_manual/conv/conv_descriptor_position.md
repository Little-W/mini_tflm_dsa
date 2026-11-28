# `conv_descriptor_position`

[卷积模块总览](../conv.md)

## 功能与时序

输入 32 位提交位置与目标位置、`p_count_width` 位行数及配置、提交、无效条件；输出 `o_equal`。

时序：复位清零保存终点；有效提交在上升沿保存提交位置加行数，配置接收优先且保持终点；目标比较为组合。

## 实例层次

![conv_descriptor_position 实例层次](../figures/conv/hierarchy/conv_descriptor_position.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_position.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/range/conv_descriptor_position.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 描述符时钟 |
| `rst_n` | 输入 | `1` | 异步低有效复位 |
| `i_configure` | 输入 | `1` | 当前周期接收新配置 |
| `i_commit` | 输入 | `1` | 当前周期提交描述符 |
| `i_invalid` | 输入 | `1` | 提交描述符未通过范围检查 |
| `i_commit_position` | 输入 | `[31:0]` | 提交描述符的空间起点 |
| `i_commit_rows` | 输入 | `[p_count_width-1:0]` | 提交描述符的有效行数 |
| `i_position` | 输入 | `[31:0]` | 当前描述符的空间起点 |
| `i_rows` | 输入 | `[p_count_width-1:0]` | 当前描述符的有效行数 |
| `i_target` | 输入 | `[31:0]` | 待接收描述符的空间起点 |
| `o_equal` | 输出 | `1` | 待接收起点紧随当前分块 |
