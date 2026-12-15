# 卷积根目录共享模块

## `conv_descriptor_admission_terms`

源文件：[`conv_descriptor_admission_terms.sv`](../../../rtl/npu/conv/conv_descriptor_admission_terms.sv)。此组合模块形成四项描述符接收前置条件。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_idle` | 输入 | 1 位，空闲阶段满足接收条件。 |
| `i_output` | 输入 | 1 位，输出阶段满足接收条件。 |
| `i_early` | 输入 | 1 位，允许提前准备下一描述符。 |
| `i_prepared` | 输入 | 1 位，准备槽含有效描述符。 |
| `i_commit_context` | 输入 | 2 位，空闲时及最后一次输出传输时的提交前置条件。 |
| `i_configure` | 输入 | 1 位，当前周期接收配置，禁止四项许可。 |
| `o_terms` | 输出 | 4 位，空闲普通、空闲快速、输出普通及输出快速许可。 |

普通许可要求不寄存描述符或准备槽为空。快速许可由 `i_commit_context` 与对应空闲、输出或提前条件组合生成；详细逐位表达式见源文件。

## `conv_descriptor_admission`

源文件：[`conv_descriptor_admission.sv`](../../../rtl/npu/conv/conv_descriptor_admission.sv)。实例化 `conv_descriptor_admission_terms` 并合并列末和快速复用条件，通过组合逻辑判断是否允许接收描述符。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_idle_context` | 输入 | 1 位，空闲时满足接收条件。 |
| `i_output_context` | 输入 | 1 位，输出阶段满足接收条件。 |
| `i_early_output` | 输入 | 1 位，允许提前准备描述符。 |
| `i_chunk_end` | 输入 | 1 位，本次输出到达分块末列。 |
| `i_prepared_valid` | 输入 | 1 位，准备槽包含有效描述符。 |
| `i_commit_context` | 输入 | 2 位，提交前置条件。 |
| `i_fast` | 输入 | 1 位，输入描述符可快速复用上下文。 |
| `i_configure` | 输入 | 1 位，当前周期接收新配置。 |
| `o_ready` | 输出 | 1 位，当前周期可接收描述符。 |

新配置接收时禁止 `o_ready`。已知控制值使用四项许可并行合并，未知控制值使用源文件中的参考表达式；此模块没有寄存器。

## `conv_descriptor_output_context`

源文件：[`conv_descriptor_output_context.sv`](../../../rtl/npu/conv/conv_descriptor_output_context.sv)。组合输出 `i_saved || (i_response && i_success)`。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_saved` | 输入 | 1 位，保存字或填充输出满足接收条件。 |
| `i_response` | 输入 | 1 位，等待响应阶段满足接收条件。 |
| `i_success` | 输入 | 1 位，当前缓存响应成功。 |
| `o_context` | 输出 | 1 位，输出阶段允许完成描述符接收。 |

## `conv_descriptor_response_admission`

源文件：[`conv_descriptor_response_admission.sv`](../../../rtl/npu/conv/conv_descriptor_response_admission.sv)。通过组合逻辑分别检查普通接收、准备槽提交与提前接收条件，最后合并配置许可和快速复用条件。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_static_ready` | 输入 | 1 位，配置与准备阶段允许接收。 |
| `i_idle_context` | 输入 | 1 位，空闲阶段满足接收条件。 |
| `i_saved_output` | 输入 | 1 位，保存字或填充输出满足行末接收条件。 |
| `i_response_output` | 输入 | 1 位，等待缓存响应阶段满足行末接收条件。 |
| `i_early_output` | 输入 | 1 位，运行项允许提前准备描述符。 |
| `i_row_last` | 输入 | 1 位，当前运行项位于最后一行。 |
| `i_chunk_end` | 输入 | 1 位，本次输出到达分块末列。 |
| `i_prepared_valid` | 输入 | 1 位，准备槽保存有效描述符。 |
| `i_error` | 输入 | 1 位，任务错误禁止提交准备项。 |
| `i_commit_context` | 输入 | 3 位，空闲、保存字及缓存响应的提交前置条件。 |
| `i_fast` | 输入 | 1 位，输入描述符可快速复用上下文。 |
| `i_configure` | 输入 | 1 位，当前周期接收配置。 |
| `i_success` | 输入 | 1 位，缓存响应成功。 |
| `i_failure` | 输入 | 1 位，缓存响应失败。 |
| `o_ready` | 输出 | 1 位，前端当前可接收描述符。 |
| `o_commit` | 输出 | 1 位，允许提交准备项。 |

`o_commit` 需要准备项有效且无错误，并满足空闲提交、末列保存字提交或末列成功响应提交条件。`o_ready` 受 `i_static_ready` 与 `!i_configure` 限制；准备项或提前接收路径还需 `i_fast`。已知控制使用并行候选，含未知位使用参考表达式。

## `conv_stream_range_after`

源文件：[`conv_stream_range_after.sv`](../../../rtl/npu/conv/conv_stream_range_after.sv)。分别检查缓存字输出和补零输出推进后是否仍在有效范围内，`i_word_output` 选择结果。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_first_allowed` | 输入 | 1 位，推进前首通道在有效范围。 |
| `i_static_lane` | 输入 | `p_lanes` 位，列数和通道状态决定的静态范围。 |
| `i_word_lane` | 输入 | `p_lanes` 位，缓存字覆盖的通道范围。 |
| `i_after_lane` | 输入 | `p_lanes` 位，各通道推进一列后的有效范围。 |
| `i_word_output` | 输入 | 1 位，当前输出使用缓存数据字。 |
| `o_after` | 输出 | 1 位，推进后满足范围条件。 |

数据输出只检查静态范围与缓存字覆盖同时有效的通道；补零输出检查静态范围内的通道。每个被检查通道均须在 `i_after_lane` 中有效，并且 `i_first_allowed` 为高。

## `registered_multiplier_s32`

源文件：[`registered_multiplier_s32.sv`](../../../rtl/common/arithmetic/registered_multiplier_s32.sv)。有符号乘法拆为四个 16 位部分积，下一寄存阶段合并为 64 位结果；两个输入寄存阶段可分别通过参数选择。

| 信号 | 方向 | 含义 |
|---|---|---|
| `clk` | 输入 | 1 位，工作时钟。 |
| `i_en` | 输入 | 1 位，所有寄存阶段的共同使能。 |
| `i_a` | 输入 | 32 位，第一个有符号乘数。 |
| `i_b` | 输入 | 32 位，第二个有符号乘数。 |
| `o_product` | 输出 | 已寄存的 64 位有符号乘积。 |

没有输入寄存时，采样操作数的使能上升沿保存部分积，下一次使能上升沿保存该结果。输入寄存打开时，对应操作数先经一次使能上升沿；两个输入寄存参数可独立设置，因此调用方须保证参与乘法的两个操作数在同一部分积保存边沿对应。`i_en=0` 时所有寄存阶段保持；模块没有复位。
