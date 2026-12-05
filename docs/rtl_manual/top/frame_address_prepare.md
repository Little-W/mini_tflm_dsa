# 帧地址准备

[返回 NPU 顶层索引](../top.md)

`frame_address_prepare` 在 `i_start && o_start_rdy && !i_abort` 时保存三个地址的计算上下文，依次计算 IA、weight 和输出地址，所有结果取低 32 位。线性布局使用起点乘字节步长再加累加维度偏移；分块布局按分块编号、累加维度块数、块内行位置及元素宽度计算。输出地址的行列位置由 `i_is_mode` 决定。三个地址各用三个乘积相位，`p_pipeline_products` 控制乘积寄存；`RESULT` 状态下 `o_result_vld` 保持至 `i_result_rdy`，`i_abort` 清除有效状态并返回空闲。

## 模块端口

类型、位宽、数组维度及默认输入值使用 RTL 原始表达式。

### `frame_address_prepare`

来源：[`frame_address_prepare.sv`](../../../rtl/npu/top/frame_address_prepare.sv)。

| 方向 | 端口声明 | 含义 |
| --- | --- | --- |
| input | `wire logic clk` | 模块工作时钟。 |
| input | `wire logic rst_n` | 低有效复位输入。 |
| input | `wire logic i_start` | 提交当前帧的地址计算请求。 |
| input | `wire logic i_abort` | 取消当前地址计算并清除结果有效状态。 |
| output | `logic o_start_rdy` | 能够接收新的帧地址请求。 |
| input | `wire logic i_result_rdy` | 调用方接收本帧的三个地址结果。 |
| output | `logic o_result_vld` | 本帧的三个地址结果有效。 |
| input | `wire logic [31:0] i_p0` | 当前帧在流式矩阵维度上的起始位置。 |
| input | `wire logic [31:0] i_q0` | 当前帧的累加维度起始位置。 |
| input | `wire logic [31:0] i_column` | 当前帧在驻留矩阵维度上的起始位置。 |
| input | `wire logic [31:0] i_total_depth` | 矩阵任务的完整累加维度长度。 |
| input | `wire logic [31:0] i_ia_base` | 流式输入操作数的字节基址。 |
| input | `wire logic [31:0] i_ia_stride` | 流式输入操作数相邻行的字节间隔。 |
| input | `wire logic i_ia_packed` | 流式输入操作数采用分块打包布局。 |
| input | `wire logic i_ia_s16` | 流式输入元素占两个字节。 |
| input | `wire logic [31:0] i_weight_base` | 驻留操作数的字节基址。 |
| input | `wire logic [31:0] i_weight_stride` | 驻留操作数相邻列的字节间隔。 |
| input | `wire logic i_weight_packed` | 驻留操作数采用分块打包布局。 |
| input | `wire logic i_weight_s16` | 驻留操作数元素占两个字节。 |
| input | `wire logic [31:0] i_dst_base` | 输出矩阵的字节基址。 |
| input | `wire logic [31:0] i_dst_stride` | 输出矩阵相邻行的字节间隔。 |
| input | `wire logic i_is_mode` | 输入驻留模式下交换输出地址的行列位置。 |
| input | `wire logic i_output_s16` | 每个输出元素占两个字节。 |
| output | `logic [31:0] o_ia_base` | 计算完成的本帧流式输入字节地址。 |
| output | `logic [31:0] o_weight_base` | 计算完成的本帧驻留操作数字节地址。 |
| output | `logic [31:0] o_dst_base` | 计算完成的本帧输出字节地址。 |
