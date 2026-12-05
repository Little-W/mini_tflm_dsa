# `conv_descriptor_read_state`

[卷积模块总览](../conv.md)

![描述符首字状态中的范围和标签比较](../figures/conv/descriptor-read-state.png)

[Draw.io 图源](../figures/conv/descriptor-read-state.drawio)

## 功能与时序

模块保存 32 位 `i_incoming_address` 的字标签、由 32 位 `i_columns` 计算的字节数，以及是否为单行、是否使用窄通道和是否命中的检查结果；输出 `[31:p_word_shift]` 的 `o_prepared_tag`、准备与运行项的等待读取标志、是否可以在一个数据字内完成的标志，以及取消请求信号。

时序：`i_accept` 保存地址上下文；`i_commit` 转移等待读取状态，`i_response_consumed` 清除运行等待；`i_configure` 或 `i_error` 清除等待状态，`i_rst_n` 异步复位。

## 实例层次

![conv_descriptor_read_state 实例层次](../figures/conv/hierarchy/conv_descriptor_read_state.png)

[Draw.io 图源](../figures/conv/hierarchy/conv_descriptor_read_state.drawio)

## 逐信号接口

来源：`rtl/npu/conv/im2col/descriptor/address/conv_descriptor_read_state.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `i_clk` | 输入 | `1` | 状态寄存器时钟 |
| `i_rst_n` | 输入 | `1` | 低有效异步复位 |
| `i_configure` | 输入 | `1` | 接收新卷积配置并清除读取状态 |
| `i_error` | 输入 | `1` | 当前任务错误并清除读取状态 |
| `i_accept` | 输入 | `1` | 接收新的准备描述符 |
| `i_commit` | 输入 | `1` | 准备描述符转入运行项 |
| `i_read_fire` | 输入 | `1` | 新描述符的首字候选进入请求寄存器 |
| `i_response_consumed` | 输入 | `1` | 当前运行项已经消费缓存响应 |
| `i_prepared_valid` | 输入 | `1` | 当前存在尚未提交的准备描述符 |
| `i_request_write` | 输入 | `1` | 请求寄存器本周期保存新候选 |
| `i_request_pending` | 输入 | `1` | 请求寄存器内存在有效候选 |
| `i_request_tag` | 输入 | `[31:p_word_shift]` | 已寄存请求地址的数据字标签 |
| `i_incoming_address` | 输入 | `[31:0]` | 待接收描述符的完整首地址 |
| `i_columns` | 输入 | `[31:0]` | 待接收描述符的有效列数 |
| `i_one_row` | 输入 | `1` | 待接收描述符只有一行 |
| `i_narrow` | 输入 | `1` | 待接收描述符限制输出通道数量 |
| `i_input_s16` | 输入 | `1` | 输入样本占两个字节 |
| `i_fast` | 输入 | `1` | 待接收描述符的快速上下文有效 |
| `i_padding` | 输入 | `1` | 待接收描述符的首位置需要填充 |
| `i_group_fits` | 输入 | `1` | 待接收描述符的列数处于当前通道组内 |
| `i_word_hit` | 输入 | `1` | 待接收描述符命中运行数据字或当前响应 |
| `o_prepared_pending` | 输出 | `1` | 准备项首字已经提交读取候选 |
| `o_active_pending` | 输出 | `1` | 运行项正在等待其首字响应 |
| `o_prepared_tag` | 输出 | `[31:p_word_shift]` | 准备项实际首地址的数据字标签 |
| `o_prepared_word_ready` | 输出 | `1` | 准备项可以复用已存在的数据字 |
| `o_single_word` | 输出 | `1` | 准备项可在一个输出拍和一个数据字内完成 |
| `o_request_cancel` | 输出 | `1` | 当前请求复用前一准备项的数据字 |
