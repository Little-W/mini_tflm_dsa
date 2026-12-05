# 运行控制

## `conv_im2col_error_operation_select`

源文件：[`conv_im2col_error_operation_select.sv`](../../../rtl/npu/conv/im2col/control/conv_im2col_error_operation_select.sv)。组合逻辑根据 `i_accept` 选择两个完整错误结果。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_accept` | 输入 | 1 位，当前输出传输被接收。 |
| `i_waiting` | 输入 | 2 位，等待传输时的完整错误标志。 |
| `i_accepted` | 输入 | 2 位，传输接收时的完整错误标志。 |
| `o_value` | 输出 | 2 位，`i_accept` 为高时选择 `i_accepted`，否则选择 `i_waiting`。 |

## `conv_im2col_error_select`

源文件：[`conv_im2col_error_select.sv`](../../../rtl/npu/conv/im2col/control/conv_im2col_error_select.sv)。组合逻辑依次优先选择配置、描述符提交和运行结果。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_configuration` | 输入 | 1 位，选择配置分支。 |
| `i_commit` | 输入 | 1 位，选择描述符提交分支。 |
| `i_configuration_value` | 输入 | 2 位，配置分支的分块错误及累计错误。 |
| `i_commit_value` | 输入 | 2 位，描述符分支的分块错误及累计错误。 |
| `i_operation_value` | 输入 | 2 位，运行分支的分块错误及累计错误。 |
| `o_value` | 输出 | 按上述优先顺序选择的 2 位错误标志。 |

## `conv_im2col_error_update`

源文件：[`conv_im2col_error_update.sv`](../../../rtl/npu/conv/im2col/control/conv_im2col_error_update.sv)。此组合模块产生下一周期待保存的累计错误和分块错误；实际寄存由外部负责。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_state` | 输入 | 27 位前端运行状态。 |
| `i_error` | 输入 | 1 位，已保存的累计错误。 |
| `i_configuration_complete` | 输入 | 1 位，配置检查结果可用。 |
| `i_configuration_ok` | 输入 | 1 位，配置检查通过。 |
| `i_cfg_fire` | 输入 | 1 位，接收新配置。 |
| `i_basic_valid` | 输入 | 1 位，新配置基本参数有效。 |
| `i_tile_commit` | 输入 | 1 位，接收描述符。 |
| `i_tile_invalid` | 输入 | 1 位，待接收描述符参数无效。 |
| `i_stream_error` | 输入 | 1 位，运行请求返回错误。 |
| `i_stream_accept` | 输入 | 1 位，当前运行输出被接收。 |
| `o_error` | 输出 | 1 位，下一周期待保存的累计错误。 |
| `o_tile_error` | 输出 | 1 位，下一周期待保存的分块错误。 |

配置检查完成时，待用累计错误取 `!i_configuration_ok`，否则继承 `i_error`。已知控制值下，新配置接收优先并输出 `!i_basic_valid`，其次描述符提交合并 `i_tile_invalid`；运行阶段在非 `DESCRIPTOR_CHECK` 状态合并 `i_stream_error`。状态位全部为零且没有运行输出接收时，累计错误置位。含未知控制值时使用源文件中的顺序 `case` 路径。

输入已知时，先形成以下三个中间条件；`∨` 表示逻辑或，`∧` 表示逻辑与。

| 中间条件 | 计算方法 |
|---|---|
| `saved_error` | `i_configuration_complete` 为 1 时取 `!i_configuration_ok`，否则取 `i_error`。 |
| `operation_failure` | 非 `DESCRIPTOR_CHECK` 状态与 `i_stream_error` 同时成立。 |
| `invalid_operation` | `i_state` 的全部位均为 0。 |

输出按下表选择，配置接收具有最高优先级：

| 条件 | `o_error` | `o_tile_error` |
|---|---|---|
| `i_cfg_fire` | `!i_basic_valid` | 0 |
| `!i_cfg_fire` ∧ `i_tile_commit` | `saved_error` ∨ `i_tile_invalid` | `i_tile_invalid` |
| `!i_cfg_fire` ∧ `!i_tile_commit` | `saved_error` ∨ `operation_failure` ∨ (`invalid_operation` ∧ `!i_stream_accept`) | `operation_failure` |

## `conv_runtime_coordinate_select`

源文件：[`conv_runtime_coordinate_select.sv`](../../../rtl/npu/conv/im2col/control/conv_runtime_coordinate_select.sv)。此组合模块生成坐标字段的数据候选，以及是否允许写入各字段的标志。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_cfg_write` | 输入 | 1 位，当前周期接收配置并保持坐标。 |
| `i_tile_commit` | 输入 | 1 位，选择描述符坐标候选。 |
| `i_stream_error` | 输入 | 1 位，缓存响应错误使运行及状态坐标保持。 |
| `i_stream_accept` | 输入 | 1 位，选择运行推进坐标候选。 |
| `i_descriptor_write` | 输入 | `p_fields` 位，分别允许写入描述符的相应字段。 |
| `i_descriptor_data` | 输入 | `p_fields × p_width` 位，描述符坐标候选。 |
| `i_stream_write` | 输入 | `p_fields` 位，运行推进时分别允许写入相应字段。 |
| `i_stream_data` | 输入 | `p_fields × p_width` 位，运行推进坐标候选。 |
| `i_state_write` | 输入 | `p_fields` 位，状态解码后分别允许写入相应字段。 |
| `i_state_data` | 输入 | `p_fields × p_width` 位，状态解码坐标候选。 |
| `o_write` | 输出 | `p_fields` 位，分别允许在当前边沿写入相应坐标字段。 |
| `o_data` | 输出 | `p_fields × p_width` 位，坐标写入数据。 |

写入条件的选择优先次序为配置接收时清零、描述符提交、运行错误时清零、流式接收、状态候选。数据选择依次优先使用描述符、流式和状态候选；只有允许写入相应字段时，输出数据才用于更新寄存器。

## `conv_runtime_wrap_difference`

源文件：[`conv_runtime_wrap_difference.sv`](../../../rtl/npu/conv/im2col/control/conv_runtime_wrap_difference.sv)。此模块组合计算 33 位模减法 `i_step - i_span`，低段借位用于选择高段结果；操作数含未知位时输出未知值。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_step` | 输入 | 16 位无符号步长。 |
| `i_span` | 输入 | 33 位空间跨度。 |
| `o_difference` | 输出 | 33 位差值。 |

## `conv_im2col_state_control`

源文件：[`conv_im2col_state_control.sv`](../../../rtl/npu/conv/im2col/control/conv_im2col_state_control.sv)。该模块组合选择前端下一状态及状态寄存器更新许可，本身不保存状态。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_state` | 输入 | 27 位，当前前端状态。 |
| `i_descriptor_state` | 输入 | 27 位，描述符决定的下一状态。 |
| `i_stream_state` | 输入 | 27 位，输出推进后的下一状态。 |
| `i_descriptor_context` | 输入 | 1 位，选择描述符状态。 |
| `i_descriptor_eligible` | 输入 | 1 位，描述符满足接收条件。 |
| `i_tile_commit` | 输入 | 1 位，当前周期接收描述符。 |
| `i_descriptor_padding` | 输入 | 1 位，保存的描述符需要填充。 |
| `i_saved_word_hit` | 输入 | 1 位，描述符命中保存字。 |
| `i_live_word_hit` | 输入 | 1 位，描述符命中当前返回字。 |
| `i_fast_position_valid` | 输入 | 1 位，输出位置快速解码有效。 |
| `i_group_shape_valid` | 输入 | 1 位，通道组支持位移解码。 |
| `i_kernel_shape_valid` | 输入 | 1 位，核宽支持位移解码。 |
| `i_group_channels` | 输入 | 16 位，每组通道数。 |
| `i_kernel_width` | 输入 | 16 位，卷积核宽度。 |
| `i_position` | 输入 | 32 位，分块起始输出位置。 |
| `i_reduction` | 输入 | 32 位，分块起始累加位置。 |
| `i_tap` | 输入 | 32 位，分块初始核位置。 |
| `i_decode_index` | 输入 | 32 位，通用解码当前计数。 |
| `i_position_valid` | 输入 | 1 位；`0<=iy<input_h`、`0<=ix<input_w` 且 `q_current<reduction_len`，表示当前采样能使用实际输入。具体判断见[前端说明](../conv/conv_im2col_frontend.md#位置有效指哪一个位置)。 |
| `i_geometry_tile` | 输入 | 1 位，分块使用几何预测。 |
| `i_column` | 输入 | `p_count_width` 位，当前输出列索引。 |
| `i_predictor_busy` | 输入 | 1 位，后续使用预测器正在工作。 |
| `i_hint_pending` | 输入 | 1 位，缓存等待预测提示。 |
| `i_word_hit` | 输入 | 1 位，当前请求命中保存字。 |
| `i_request_ready` | 输入 | 1 位，当前请求可被接收。 |
| `i_response_failure` | 输入 | 1 位，缓存响应失败。 |
| `i_stream_error` | 输入 | 1 位，运行请求发生错误。 |
| `i_output_accept` | 输入 | 1 位，当前输出被接收。 |
| `i_cfg_valid` | 输入 | 1 位，新配置有效。 |
| `i_cfg_ready` | 输入 | 1 位，新配置可被接收。 |
| `o_selected_state` | 输出 | 27 位，所选下一运行状态。 |
| `o_state_update` | 输出 | 1 位，允许运行状态寄存器更新。 |

`DESCRIPTOR_CHECK` 根据填充和字命中选择 `ZERO_STREAM`、`STREAM` 或 `FETCH`；流式状态选择 `i_stream_state`；`P/Q/K` 解码状态按快速解码条件进入下一阶段或启动通用解码；坐标和地址阶段依次推进，位置无效时转入 `ZERO_STREAM`，`FETCH` 根据命中选择 `STREAM` 或 `WAIT_WORD`。描述符上下文覆盖普通下一状态，`WAIT_WORD` 中响应失败覆盖并选择 `IDLE`。

流式三状态仅在错误或输出接收时允许更新；`P_WAIT`、`Q_WAIT`、`K_WAIT` 分别等待解码计数等于相应目标。`ADDRESS` 在有效几何首列且预测器或提示尚忙时等待；`FETCH` 等待命中或请求就绪；`IDLE` 等待描述符满足接收条件。配置握手强制关闭状态更新。

![状态候选的组合选择](../figures/conv-request/state-choice.png)

图示输入已知时的状态候选选择；状态更新许可由 `o_state_update` 控制。
可编辑图源：[`state-choice.drawio`](../figures/conv-request/state-choice.drawio)。

## `conv_im2col_runtime_registers`

源文件：[`conv_im2col_runtime_registers.sv`](../../../rtl/npu/conv/im2col/control/conv_im2col_runtime_registers.sv)。该模块保存卷积配置、描述符、坐标、地址、数据字、预测提示及历史状态。

[运行寄存器逐信号接口表](../figures/conv-request/runtime-registers-ports.md)列出每个输入和输出的方向、位宽及作用。

主寄存器组异步复位，坐标写入允许信号由 `conv_runtime_coordinate_select` 产生；部分解码与坐标算术寄存器仅在时钟沿按状态更新，复位期间保持。配置握手在主要状态选择中优先于描述符提交、运行错误和运行输出接收。描述符有效时保存分块索引与尺寸，快速描述符还保存已准备坐标和地址；运行输出接收时更新行列计数、累加位置和相应坐标。`o_tile_done` 每周期默认取 `i_finishing_tile`，接收到分块末行末列输出时也置位。配置准备阶段分步保存乘积、回绕位移和检查结果；预测完成保存提示，预测启动清除提示有效位。字数据可在描述符检查命中或 `WAIT_WORD` 输出握手时保存，后者位于源码中较后的赋值位置。

主要状态字段的选择顺序如下。独立的数据字、配置准备和提示寄存器仍按上文所述条件更新。

| 条件 | 主要状态字段的处理 |
|---|---|
| `i_cfg_valid && i_cfg_ready` | 保存配置并清除运行上下文的有效标志。 |
| 否则，`i_tile_commit` 且描述符有效 | 保存分块索引、尺寸和槽号；快速描述符同时保存已准备坐标和地址。 |
| 否则，`i_tile_commit` 且描述符无效 | 不写入该描述符的运行字段。 |
| 否则，`i_stream_response_error` | 本分支不推进运行字段。 |
| 否则，`i_stream_operation_accept` | 根据 `i_stream_update` 更新坐标、像素及通道组地址等字段。 |
| 以上条件均不成立 | 按当前解码或地址状态处理相应字段。 |
