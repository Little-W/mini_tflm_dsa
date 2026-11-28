# `registered_multiplier_s32`

[卷积模块总览](../conv.md)

## 功能与时序

`registered_multiplier_s32` 接收 `i_a` 和 `i_b` 两个 32 位有符号输入，输出 64 位 `o_product`。使能 `i_en` 共同推进可选输入寄存器、部分积寄存器和乘积寄存器，关闭使能时保持。`p_input_register` 和 `p_b_input_register` 分别控制输入 A、B 的寄存。`vector_scalar_multiplier` 例化该模块并将 `i_en` 接为常量 1；其 `a`、`b` 与 `product` 分别连接两个输入和乘积输出，默认配置具有部分积与最终乘积两个寄存边沿。

## 逐信号接口

来源：`rtl/npu/conv/registered_multiplier_s32.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 模块工作时钟。 |
| `i_en` | 输入 | `1` | 共同推进输入寄存与乘法流水的使能。 |
| `i_a` | 输入 | `[31:0]` | 第一个三十二位有符号乘数。 |
| `i_b` | 输入 | `[31:0]` | 第二个三十二位有符号乘数。 |
| `o_product` | 输出 | `[63:0]` | 寄存后的完整六十四位有符号乘积。 |
