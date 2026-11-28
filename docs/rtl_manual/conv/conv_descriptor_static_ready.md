# `conv_descriptor_static_ready`

[卷积模块总览](../conv.md)

## 功能与时序

配置阶段和地址阶段均为零、`i_configured` 有效且 `i_error` 与 5 位 `i_pending` 全零时输出 `o_ready`。

时序：组合。

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/admission/conv_descriptor_static_ready.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_config_phase` | 输入 | `[2:0]` | 配置参数计算阶段 |
| `i_address_phase` | 输入 | `[1:0]` | 地址步长准备阶段 |
| `i_configured` | 输入 | `1` | 当前卷积配置已经保存 |
| `i_error` | 输入 | `1` | 当前任务存在错误 |
| `i_pending` | 输入 | `[4:0]` | 预测计算、预测配置及缓存配置的五项等待状态 |
| `o_ready` | 输出 | `1` | 当前配置允许接收描述符 |
