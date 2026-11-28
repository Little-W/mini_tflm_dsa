# `conv_im2col_descriptor_state`

[卷积模块总览](../conv.md)

## 功能与时序

根据 `i_invalid`、`i_fast`、`i_padding`、`i_word_hit`、`i_cache_req_ready` 选择枚举 `o_state`；快速路径可选择检查、零填充、数据流、等待字或发起读取状态。

时序：组合；`p_register_descriptor` 影响状态选择。

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/admission/conv_im2col_descriptor_state.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_invalid` | 输入 | `1` | 描述符参数超出有效范围。 |
| `i_fast` | 输入 | `1` | 描述符具有已准备的快速路径数据。 |
| `i_padding` | 输入 | `1` | 描述符首个输出位置为填充。 |
| `i_word_hit` | 输入 | `1` | 描述符命中已保存或返回的缓存字。 |
| `i_cache_req_ready` | 输入 | `1` | 缓存请求能够被接收。 |
| `o_state` | 输出 | `$bits(conv_im2col_frontend_pkg::st_t)` | 描述符接收后的运行状态。 |
