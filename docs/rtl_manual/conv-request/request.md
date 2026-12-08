# 请求生成

## `conv_im2col_address_sources`

源文件：[`conv_im2col_address_sources.sv`](../../../rtl/npu/conv/im2col/request/conv_im2col_address_sources.sv)。此组合模块分别生成缓存地址和保存地址的来源选择位。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_tap` | 输入 | 1 位，选择下一卷积核位置。 |
| `i_incoming` | 输入 | 1 位，选择正在接收的描述符。 |
| `i_row` | 输入 | 1 位，选择下一输出行地址。 |
| `i_stream` | 输入 | 1 位，选择连续读取地址。 |
| `i_row_metadata` | 输入 | 1 位，保存请求时选择下一行的请求信息。 |
| `o_cache` | 输出 | 五位缓存地址来源选择，位 0 至 4 分别对应输入描述符、核位置、行、流及默认来源。 |
| `o_saved` | 输出 | 五位保存地址来源选择，位 0 至 4 分别对应输入描述符、核位置、下一行请求信息、流及默认来源。 |

对于 `o_cache`，选择优先次序为 `i_tap`、`i_incoming`、`i_row`、`i_stream`、默认来源；对于 `o_saved`，`i_row_metadata` 优先，其余依次为 `i_tap`、`i_incoming`、`i_stream` 和默认来源。模块没有寄存器和握手状态。

## `conv_request_address_select`

源文件：[`conv_request_address_select.sv`](../../../rtl/npu/conv/im2col/request/context/conv_request_address_select.sv)。通过组合逻辑对五个候选进行逐位掩码与或；当多位选择同时有效时，各路结果会一起参与归并。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_select` | 输入 | 5 位，依次选择描述符、下一核位置、下一行、连续读取和当前位置。 |
| `i_data` | 输入 | 五个 `p_width` 位地址候选。 |
| `o_data` | 输出 | `p_width` 位，选择结果。 |

## `conv_request_pixel_select`

源文件：[`conv_request_pixel_select.sv`](../../../rtl/npu/conv/im2col/request/context/conv_request_pixel_select.sv)。以分组与或归并描述符候选，并根据来源控制选择描述符或运行值；运行值优先选择行，再选择核位置，最后选择当前位置。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_descriptor` | 输入 | 1 位，选择描述符候选。 |
| `i_row` | 输入 | 1 位，选择下一行候选。 |
| `i_tap` | 输入 | 1 位，选择下一核位置候选。 |
| `i_incoming_select` | 输入 | 10 位，描述符候选选择。 |
| `i_incoming_pixel` | 输入 | 十个 `p_width` 位描述符字段候选。 |
| `i_running_pixel` | 输入 | 下一行、下一核位置及当前位置三个 `p_width` 位字段。 |
| `o_pixel` | 输出 | `p_width` 位，所选字段。 |

## `conv_im2col_format_match`

源文件：[`conv_im2col_format_match.sv`](../../../rtl/npu/conv/im2col/request/row_lookahead/conv_im2col_format_match.sv)。组合逻辑按六位分组比较输入与参数 `p_match`，由 `zero_reduce` 检查各组不匹配标志是否全部为零。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_value` | 输入 | `p_width` 位拼接格式字段。 |
| `o_match` | 输出 | 1 位，所有字段匹配常量。 |

## `conv_im2col_lookahead_issue`

源文件：[`conv_im2col_lookahead_issue.sv`](../../../rtl/npu/conv/im2col/request/row_lookahead/conv_im2col_lookahead_issue.sv)。通过组合逻辑判断是否允许提前请求；全部条件明确为真才输出有效。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_format_ready` | 输入 | 1 位，格式与分块字段满足连续读取条件。 |
| `i_stream` | 输入 | 1 位，运行项处于等待或输出缓存数据的阶段。 |
| `i_active` | 输入 | 1 位，连续读取上下文已建立。 |
| `i_seed_range` | 输入 | 1 位，第一项满足下一行读取条件，并且位于分块行范围内。 |
| `i_continuing_range` | 输入 | 1 位，后续项位于分块及图像范围内。 |
| `i_clear` | 输入 | 1 位，当前周期清除连续读取状态。 |
| `o_issue` | 输出 | 1 位，满足格式、运行、范围且未清除时发出候选。 |

## `conv_im2col_future_request`

源文件：[`conv_im2col_future_request.sv`](../../../rtl/npu/conv/im2col/request/pipeline/conv_im2col_future_request.sv)。可选地在等待当前数据时提前保存同一运行项的下一次读取。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_clk` | 输入 | 1 位，请求预约状态时钟。 |
| `i_rst_n` | 输入 | 1 位，低有效异步复位。 |
| `i_clear` | 输入 | 4 位，清除条件。 |
| `i_wait` | 输入 | 1 位，当前运行项正在等待已有读取的响应。 |
| `i_selected` | 输入 | 1 位，当前输出推进后需要读取新数据字。 |
| `i_row_reserved` | 输入 | 1 位，连续行请求占用或即将占用请求寄存器。 |
| `i_capture_ready` | 输入 | 1 位，请求槽允许保存下一读取。 |
| `i_consume` | 输入 | 1 位，当前运行输出被接收。 |
| `o_issue` | 输出 | 1 位，下一读取需要保存。 |
| `o_preissued` | 输出 | 1 位，下一读取已经保存。 |

`p_enabled=1` 时，等待、需要下一字、行请求未占用、尚未发出且没有清除条件共同决定 `o_issue`；`o_issue && i_capture_ready` 在上升沿置位保存标志。复位、任意 `i_clear` 或 `i_consume` 优先清除标志。`p_enabled=0` 时两个输出恒为零。

## `conv_im2col_request_preissued`

源文件：[`conv_im2col_request_preissued.sv`](../../../rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_preissued.sv)。通过组合逻辑检查提前请求条件，条件明确为真时输出一。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_candidate` | 输入 | 1 位，提前请求覆盖下一分块行。 |
| `i_clear` | 输入 | 4 位，配置、错误和提交清除条件。 |
| `o_preissued` | 输出 | 1 位，候选有效且没有清除条件。 |

## `conv_im2col_request_write_enable`

源文件：[`conv_im2col_request_write_enable.sv`](../../../rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_write_enable.sv)。计算字段写入许可；`p_metadata=1` 时，连续读取已开始且当前继续发出时保持原有事件信息。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_capture_ready` | 输入 | 1 位，请求槽为空或现有项目可消费、取消。 |
| `i_lookahead_active` | 输入 | 1 位，连续读取上下文有效。 |
| `i_lookahead_issue` | 输入 | 1 位，连续读取候选需要保存。 |
| `i_error` | 输入 | 1 位，当前任务错误。 |
| `i_request_valid` | 输入 | 1 位，普通运行项或描述符需要发出请求。 |
| `i_lookahead_preissued` | 输入 | 1 位，普通运行项对应的请求已经提前发出。 |
| `o_write` | 输出 | 1 位，当前边沿允许保存相应字段组。 |

## `conv_im2col_request_data_select`

源文件：[`conv_im2col_request_data_select.sv`](../../../rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_data_select.sv)。`i_issue` 为高时选择连续首项或后续项，否则选择普通数据；当 `i_issue` 未知时按过程式 `if` 使用普通数据。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_issue` | 输入 | 1 位，当前请求使用连续像素候选。 |
| `i_continuing` | 输入 | 1 位，连续候选已建立地址游标。 |
| `i_normal` | 输入 | `p_width` 位，普通请求数据。 |
| `i_seed` | 输入 | `p_width` 位，连续读取首项数据。 |
| `i_following` | 输入 | `p_width` 位，连续读取后续项数据。 |
| `o_data` | 输出 | `p_width` 位，所选数据。 |

## `conv_request_index_register`

源文件：[`conv_request_index_register.sv`](../../../rtl/npu/conv/im2col/request/pipeline/conv_request_index_register.sv)。写入时同步保存像素、有效移位和参考索引；输出索引由保存的像素及移位组合生成。此寄存器组没有复位。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_clk` | 输入 | 1 位，请求索引寄存器时钟。 |
| `i_write` | 输入 | 1 位，允许在当前边沿更新像素位置和索引信息。 |
| `i_pixel` | 输入 | 32 位，未缩放像素位置。 |
| `i_reference` | 输入 | 32 位，像素及格式对应的参考索引。 |
| `i_short_pixel` | 输入 | 1 位，选择按窗口粒度缩放像素位置。 |
| `i_shift` | 输入 | 5 位，窗口右移位数。 |
| `o_index` | 输出 | 32 位，保存请求的窗口索引。 |
| `o_pixel` | 输出 | 32 位，保存请求的未缩放像素位置。 |

在 `i_write` 上升沿保存全部输入；输入均已知时，`o_index` 为保存像素右移保存的有效移位量，否则取保存的 `i_reference`。

## `conv_im2col_request_pipeline`

源文件：[`conv_im2col_request_pipeline.sv`](../../../rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_pipeline.sv)。该模块管理正式缓存请求寄存器，并可提前保存连续行请求或同一运行项的下一请求。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_clk` | 输入 | 1 位，请求流水时钟。 |
| `i_rst_n` | 输入 | 1 位，低有效异步复位。 |
| `i_configure` | 输入 | 1 位，接收新配置。 |
| `i_error` | 输入 | 1 位，任务已记录错误。 |
| `i_response_failure` | 输入 | 1 位，返回发生错误并停止提前请求。 |
| `i_tile_commit` | 输入 | 1 位，提交新运行分块。 |
| `i_configuration` | 输入 | `$bits(conv_cfg_t)` 位，当前卷积配置。 |
| `i_request_valid` | 输入 | 1 位，普通运行或描述符请求有效。 |
| `i_cache_ready` | 输入 | 1 位，缓存可接收请求槽项目。 |
| `i_cancel` | 输入 | 1 位，保存请求可复用已有数据字。 |
| `i_address` | 输入 | 32 位，普通请求字节地址。 |
| `i_pixel` | 输入 | 32 位，普通请求未缩放像素。 |
| `i_index_reference` | 输入 | 32 位，普通请求的参考窗口索引。 |
| `i_short_pixel` | 输入 | 1 位，请求索引按窗口粒度缩放。 |
| `i_index_shift` | 输入 | 5 位，窗口右移量。 |
| `i_index_valid` | 输入 | 1 位，请求的窗口索引有效。 |
| `i_geometry` | 输入 | 1 位，请求使用几何预测格式。 |
| `i_event_first` | 输入 | 1 位，标记本请求是当前几何预测事件的第一个请求。 |
| `i_epoch` | 输入 | 32 位，请求所读通道数据的分段编号。 |
| `i_y` | 输入 | 16 位，请求对应输入行。 |
| `i_progress` | 输入 | 32 位，请求对应输出行进度。 |
| `i_stream` | 输入 | 1 位，当前项正在等待或输出缓存数据。 |
| `i_wait` | 输入 | 1 位，当前项等待已发出数据字。 |
| `i_future` | 输入 | 1 位，输出推进后需要下一个完整数据字。 |
| `i_advance` | 输入 | 1 位，当前输出被下游接收。 |
| `i_row_eligible` | 输入 | 1 位，下一分块行满足读取条件。 |
| `i_row_wrap` | 输入 | 1 位，下一分块行跨越输出图像行边界。 |
| `i_narrow` | 输入 | 1 位，当前分块限制输出通道数量。 |
| `i_past_active` | 输入 | 1 位，输出已越过有效累加范围。 |
| `i_row` | 输入 | `p_count_width` 位，当前分块行号。 |
| `i_rows` | 输入 | `p_count_width` 位，分块行数。 |
| `i_column` | 输入 | `p_count_width` 位，当前分块列号。 |
| `i_columns` | 输入 | `p_count_width` 位，每行总列数。 |
| `i_active_columns` | 输入 | `p_count_width` 位，每行有效列数。 |
| `i_channel` | 输入 | 16 位，当前通道号。 |
| `i_initial_channel` | 输入 | 16 位，分块行起始通道号。 |
| `i_next_row` | 输入 | `p_count_width` 位，下一分块行号。 |
| `i_next_input_x` | 输入 | 16 位，下一分块行输入列坐标。 |
| `i_output_x` | 输入 | 16 位，当前输出列坐标。 |
| `i_seed_address` | 输入 | 32 位，下一分块行准备地址。 |
| `i_seed_pixel` | 输入 | 32 位，下一分块行像素位置。 |
| `o_request_valid` | 输出 | 1 位，进入请求流水的项目有效。 |
| `o_request_ready` | 输出 | 1 位，运行状态可继续缓存请求步骤。 |
| `o_capture_ready` | 输出 | 1 位，本周期允许保存地址与索引格式。 |
| `o_cache_valid` | 输出 | 1 位，缓存端口正式请求有效。 |
| `o_pending` | 输出 | 1 位，请求寄存器保存有效项目。 |
| `o_preview_valid` | 输出 | 1 位，保存地址与索引可用于同步预读。 |
| `o_capture_tag` | 输出 | `[31:p_word_shift]`，本周期选中的请求地址标签。 |
| `o_address` | 输出 | 32 位，保存请求地址。 |
| `o_index` | 输出 | 32 位，保存请求窗口索引。 |
| `o_index_valid` | 输出 | 1 位，保存请求窗口索引有效。 |
| `o_geometry` | 输出 | 1 位，保存请求使用几何预测格式。 |
| `o_event_first` | 输出 | 1 位，保存本请求是否为当前几何事件第一个请求的标志。 |
| `o_epoch` | 输出 | 32 位，保存请求所读通道数据的分段编号。 |
| `o_y` | 输出 | 16 位，保存请求输入行。 |
| `o_progress` | 输出 | 32 位，保存请求输出行进度。 |

槽可保存条件为 `!o_pending || i_cache_ready || i_cancel`。寄存模式下，`o_cache_valid = o_pending && !i_cancel`，槽可保存时在上升沿以 `o_request_valid` 更新 `o_pending`；非寄存模式下 `o_cache_valid` 组合跟随请求有效。连续行预读和下一字提前请求仅在启用寄存且响应深度大于一时由各自参数启用。已提前发出的请求可以使运行请求就绪，避免重复发出；连续请求期间事件信息的写入许可单独控制，以保持同一事件信息。`o_pending` 和 `o_preview_valid` 异步复位，其余数据寄存器在各自写入条件成立时更新。

`u_future` 的 `future_issue` 和 `future_preissued` 参与请求有效与就绪计算；`future_preissued` 还参与清除 `u_lookahead`。反方向上，连续行请求的活动状态、发出标志及已发出标志共同构成 `u_future` 的行预留条件。

| 条件或信号 | 请求流水行为 |
|---|---|
| `!o_pending || i_cache_ready || i_cancel` | 请求槽可以保存新项。 |
| 无错误，且连续行请求、下一字提前请求或未提前发出的普通请求有效 | `o_request_valid` 有效。 |
| `p_registered=1` | `o_cache_valid = o_pending && !i_cancel`；请求已提前发出也允许运行步骤继续。 |
| `p_registered=0` | `o_cache_valid` 跟随 `o_request_valid`，`o_request_ready` 跟随 `i_cache_ready`。 |
| `o_capture_ready` | 在上升沿保存选中的地址和索引。 |
| `metadata_write` | 在上升沿保存事件及位置字段；连续预读发出期间可以保持已有事件字段。 |

![寄存请求的保持与更新](../figures/conv-request/request-pending-flow.png)

图示 `p_registered=1` 时 `o_pending` 的复位、更新及等待条件；底部列出相关的组合输出条件。可编辑图源：[`request-pending-flow.drawio`](../figures/conv-request/request-pending-flow.drawio)。

### 请求寄存器等待缓存接收的时序

下图示例设置 `p_registered=1`，且没有错误、取消、提前请求或连续行请求。上升沿 2 同时采样到 `i_request_valid` 和 `o_request_ready` 为高，保存请求地址 A；该边沿后 `o_pending` 与 `o_cache_valid` 置高。缓存暂不接收期间，保存的地址和请求有效位保持。`i_cache_ready` 在上升沿 5 为高，缓存接收请求，该边沿后 `o_pending` 和 `o_cache_valid` 清零。图中 `i_cache_ready` 的等待时长是示例条件，阴影表示该时段的地址值未指定。

![请求寄存器等待缓存接收的时序](../figures/conv-request/request-slot-handshake.png)

时序图源文件：[WaveJSON](../figures/conv-request/request-slot-handshake.json5)，[SVG](../figures/conv-request/request-slot-handshake.svg)，[离线查看与编辑](../figures/conv-request/request-slot-handshake.html)。

请求接替、取消及提前准备等交互，见[前端复杂请求时序用例](../timing/frontend.md)。

## `conv_im2col_request_payload`

源文件：[`conv_im2col_request_payload.sv`](../../../rtl/npu/conv/im2col/request/pipeline/conv_im2col_request_payload.sv)。组合选择普通请求、连续读取首项或后续项；后续项地址取已保存地址的字索引加一后补零低位，像素位置加一，均为定宽结果。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_select` | 输入 | 3 位，普通、连续首项及后续项选择。 |
| `i_issue` | 输入 | 1 位，控制选择模式下发出连续请求。 |
| `i_continuing` | 输入 | 1 位，控制选择模式下使用已建立上下文的后续项。 |
| `i_address` | 输入 | 32 位，普通请求地址。 |
| `i_pixel` | 输入 | 32 位，普通请求像素位置。 |
| `i_seed_address` | 输入 | 32 位，连续请求首项地址。 |
| `i_seed_pixel` | 输入 | 32 位，连续请求首项像素。 |
| `i_saved_address` | 输入 | 32 位，最近保存的请求地址。 |
| `i_saved_pixel` | 输入 | 32 位，最近保存的请求像素。 |
| `o_address` | 输出 | 32 位，所选请求地址。 |
| `o_pixel` | 输出 | 32 位，所选请求像素。 |

`p_control_select=1` 使用 `i_issue` 和 `i_continuing` 选择；为零时使用 `i_select` 进行与或归并，并在仿真四态输入下对明确单选候选保留原始数据。

## `conv_im2col_row_lookahead`

源文件：[`conv_im2col_row_lookahead.sv`](../../../rtl/npu/conv/im2col/request/row_lookahead/conv_im2col_row_lookahead.sv)。在满足完整像素格式条件时，提前保存同一分块内连续输出位置的行请求上下文。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_clk` | 输入 | 1 位，提前请求状态时钟。 |
| `i_rst_n` | 输入 | 1 位，低有效异步复位。 |
| `i_clear` | 输入 | 1 位，清空提前请求状态。 |
| `i_configuration` | 输入 | `$bits(conv_cfg_t)` 位，当前输入格式、尺寸和步长。 |
| `i_stream` | 输入 | 1 位，运行项等待或输出缓存数据。 |
| `i_row_eligible` | 输入 | 1 位，下一行可发起读取。 |
| `i_row_wrap` | 输入 | 1 位，下一行跨越输出图像行边界。 |
| `i_narrow` | 输入 | 1 位，分块使用窄输出格式。 |
| `i_past_active` | 输入 | 1 位，当前输出越过有效累加范围。 |
| `i_row` | 输入 | `p_count_width` 位，当前分块行号。 |
| `i_rows` | 输入 | `p_count_width` 位，分块行数。 |
| `i_column` | 输入 | `p_count_width` 位，当前分块列号。 |
| `i_columns` | 输入 | `p_count_width` 位，每行总列数。 |
| `i_active_columns` | 输入 | `p_count_width` 位，每行有效列数。 |
| `i_channel` | 输入 | 16 位，当前核位置的通道号。 |
| `i_initial_channel` | 输入 | 16 位，每行起始通道号。 |
| `i_next_row` | 输入 | `p_count_width` 位，下一分块行号。 |
| `i_next_input_x` | 输入 | 16 位，下一行对应的输入列坐标。 |
| `i_output_x` | 输入 | 16 位，当前输出列坐标。 |
| `i_capture_ready` | 输入 | 1 位，请求寄存器可保存候选。 |
| `o_active` | 输出 | 1 位，连续像素提前请求上下文有效。 |
| `o_issue` | 输出 | 1 位，候选需要进入请求寄存器。 |
| `o_preissued` | 输出 | 1 位，下一行请求已经发出。 |
| `o_continuing` | 输出 | 1 位，候选使用已建立的连续上下文。 |
| `o_preissued_candidate` | 输出 | 1 位，表示提前请求已覆盖当前读取需求；此结果尚未合并清除条件。 |

格式匹配要求 8 位输入、输入通道数及组通道数等于缓存字节数、组偏移为零、水平步长为一、输入基址对齐、当前列和通道为零、总列数及有效列数等于缓存字节数，且非窄输出与非越界。首项还要求下一行有效、未换行且在分块范围；后续项检查保存的下一行、输入列及输出列范围。`o_issue && i_capture_ready` 的上升沿保存已发行号及后续坐标；`i_clear` 或上下文耗尽优先清除活动位。数据寄存器不复位，只有活动位异步复位。

## `conv_im2col_row_request`

源文件：[`conv_im2col_row_request.sv`](../../../rtl/npu/conv/im2col/request/conv_im2col_row_request.sv)。预先计算下一输出位置的地址、像素和填充状态，也并行准备两步前进候选。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_clk` | 输入 | 1 位，行请求寄存器时钟。 |
| `i_rst_n` | 输入 | 1 位，低有效异步复位。 |
| `i_cfg_fire` | 输入 | 1 位，当前周期接收配置。 |
| `i_error` | 输入 | 1 位，当前任务发生错误。 |
| `i_configuration` | 输入 | `$bits(conv_cfg_t)` 位，当前卷积配置。 |
| `i_step_phase` | 输入 | 2 位，地址增量准备阶段。 |
| `i_base_valid` | 输入 | 1 位，当前行起点地址有效。 |
| `i_coordinate_valid` | 输入 | 1 位，当前输入坐标与地址对应。 |
| `i_geometry` | 输入 | 1 位，描述符使用逐项几何计算。 |
| `i_tile_commit` | 输入 | 1 位，提交准备描述符。 |
| `i_commit_next_row` | 输入 | 1 位，提交项继承末行的下一空间位置。 |
| `i_advance` | 输入 | 1 位，当前输出接收并推进下一行。 |
| `i_row_wrap` | 输入 | 1 位，输出列推进时换行。 |
| `i_output_x` | 输入 | 16 位，当前输出列坐标。 |
| `i_second_last_x` | 输入 | 16 位，倒数第二输出列坐标。 |
| `i_base_address` | 输入 | 32 位，当前行起点字节地址。 |
| `i_base_pixel` | 输入 | 32 位，当前行起点像素索引。 |
| `i_base_coordinate` | 输入 | `2 × p_coord_width` 位，行起点输入列和行坐标。 |
| `i_wrap_dx` | 输入 | 33 位有符号数，输出换行的输入列位移。 |
| `i_pair_dx` | 输入 | 33 位有符号数，两步内换行一次的输入列位移。 |
| `i_wrap_pixels` | 输入 | 33 位有符号数，输出换行的像素位移。 |
| `i_step_bytes` | 输入 | 32 位，沿列推进的字节位移。 |
| `i_wrap_bytes` | 输入 | 32 位，输出换行的字节位移。 |
| `i_next_address` | 输入 | 32 位，运行项计算的下一行地址。 |
| `i_next_pixel` | 输入 | 32 位，运行项计算的下一行像素索引。 |
| `i_next_y` | 输入 | `p_coord_width` 位，下一输入行坐标。 |
| `i_next_padding` | 输入 | 1 位，下一行起点需要填充。 |
| `o_valid` | 输出 | 1 位，下一行寄存内容有效。 |
| `o_address` | 输出 | 32 位，准备好的下一行地址。 |
| `o_pixel` | 输出 | 32 位，准备好的下一行像素索引。 |
| `o_y` | 输出 | `p_coord_width` 位，准备好的下一输入行坐标。 |
| `o_padding` | 输出 | 1 位，准备好的下一行填充标志。 |

`p_enabled=1` 时，`i_step_phase==0` 的上升沿保存两步位移；每个上升沿按提交或推进条件选择两步候选或普通下一项并保存数据。有效位异步复位，配置接收或错误清除；分块提交时还要求 `i_commit_next_row`，其他周期要求基址和坐标有效且非几何模式。`p_enabled=0` 时直接输出 `i_next_*`，`o_valid` 恒为一。

| 两步候选选择条件 | 地址、像素和坐标的推进方式 |
|---|---|
| `i_configuration.output_w == 1` | 使用两次换行的位移。 |
| 输出宽度不为 1，且 `i_row_wrap` 或当前列为倒数第二列 | 使用一次换行和一次横向步进的位移。 |
| 其余情况 | 使用两次横向步进的位移。 |

`p_enabled=1` 时，提交分块由 `i_commit_next_row` 选择是否保存两步候选；未提交时由 `i_advance` 选择。未选中两步候选时保存 `i_next_address`、`i_next_pixel`、`i_next_y` 和 `i_next_padding`。

## `conv_im2col_payload_select`

源文件：[`conv_im2col_payload_select.sv`](../../../rtl/npu/conv/im2col/request/conv_im2col_payload_select.sv)。组合选择待保存的核列和两个通道组地址。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_state` | 输入 | 27 位，前端运行状态。 |
| `i_descriptor` | 输入 | 1 位，选择描述符准备数据。 |
| `i_select` | 输入 | 10 位，描述符候选选择。 |
| `i_kernel_candidate` | 输入 | `10 × 16` 位，描述符核列候选。 |
| `i_group_candidate` | 输入 | `10 × 32` 位，描述符组地址候选。 |
| `i_saved_kernel_column` | 输入 | 16 位，已准备描述符核列。 |
| `i_chunk_end` | 输入 | 1 位，输出到达行末。 |
| `i_kernel_shape_valid` | 输入 | 1 位，核宽支持位移解码。 |
| `i_decoded_kernel_column` | 输入 | 16 位，位移解码核列。 |
| `i_kernel_decode` | 输入 | 6 位，三列核的行列解码。 |
| `i_decode_inner` | 输入 | 32 位，通用除法解码余数。 |
| `i_initial_kernel_column` | 输入 | 32 位，分块初始核列。 |
| `i_kernel_column` | 输入 | 32 位，当前核列。 |
| `i_tap_wrap` | 输入 | 1 位，核位置沿列推进时换行。 |
| `i_group_base` | 输入 | 32 位，当前输入像素组起始地址。 |
| `i_next_row_group` | 输入 | 32 位，下一输出行组地址。 |
| `i_next_tap_address` | 输入 | 32 位，下一核位置输入地址。 |
| `i_group_reference` | 输入 | `2 × 32` 位，运行核位置和行起点地址。 |
| `o_kernel_column` | 输出 | 16 位，待保存的核列。 |
| `o_group` | 输出 | `2 × 32` 位，待保存的核位置和行起点组地址。 |

`p_register_descriptor=0` 时独热归并十种描述符候选及运行候选；运行核列依次优先选择 `K_WAIT` 余数、`K_DECODE` 结果、行末初始核列、普通推进。寄存描述符模式采用已保存核列和组参考值。仿真遇未知控制或数据时使用参考路径。

下表列出 `p_register_descriptor=0`、控制和候选数据均已知时的核列选择。描述符候选的 `i_select` 按独热方式选择。

| 条件，按优先级排列 | `o_kernel_column` |
|---|---|
| `i_descriptor` | 所选 `i_kernel_candidate`。 |
| 非描述符，状态为 `K_WAIT` | `i_decode_inner` 的低 16 位。 |
| 非描述符，状态为 `K_DECODE`，且 `i_kernel_shape_valid` | `i_decoded_kernel_column`。 |
| 非描述符，状态为 `K_DECODE`，且 `!i_kernel_shape_valid` | `i_kernel_decode[1:0]` 零扩展。 |
| 非描述符，非上述解码状态，且 `i_chunk_end` | `i_initial_kernel_column` 的低 16 位。 |
| 非描述符，非上述解码状态，非行末，且 `i_tap_wrap` | 0。 |
| 非描述符，非上述解码状态，非行末，且 `!i_tap_wrap` | `i_kernel_column + 1` 的低 16 位。 |

两个组地址独立于核列候选完成选择。下表中的组地址按 `{o_group[1], o_group[0]}` 顺序排列：

| 条件，按优先级排列 | 两个组地址 |
|---|---|
| `i_descriptor` | 所选 `i_group_candidate` 分别用于两个地址。 |
| 非描述符，状态为 `ADDRESS_CHANNEL` | `{i_group_base, i_group_base}`。 |
| 非描述符，非 `ADDRESS_CHANNEL`，且 `i_chunk_end` | `{i_next_row_group, i_next_row_group}`。 |
| 非描述符，非 `ADDRESS_CHANNEL`，且 `!i_chunk_end` | `{i_next_row_group, i_next_tap_address}`。 |

## `conv_im2col_request_context`

源文件：[`conv_im2col_request_context.sv`](../../../rtl/npu/conv/im2col/request/context/conv_im2col_request_context.sv)。此组合模块选择缓存请求的字节地址、缓存索引、输入行号、所服务的输出行号和通道分段编号。输入行号属于原始图像，输出行号属于卷积结果图；两张图均从最上行的编号 0 开始。通道分段编号由组起点与组内通道偏移换算得到，完整定义和数值例子见[窗口缓存说明](../design/window-cache-reuse.md)。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_configuration` | 输入 | `$bits(conv_cfg_t)` 位，当前卷积配置。 |
| `i_descriptor` | 输入 | 1 位，请求选择输入描述符。 |
| `i_row_metadata` | 输入 | 1 位，请求信息选择下一输出行。 |
| `i_tap` | 输入 | 1 位，选择下一核位置。 |
| `i_row` | 输入 | 1 位，请求地址选择下一输出行。 |
| `i_stream` | 输入 | 1 位，选择连续输出位置。 |
| `i_select` | 输入 | 10 位，描述符候选选择。 |
| `i_address_candidate` | 输入 | `10 × 32` 位，描述符地址候选。 |
| `i_pixel_candidate` | 输入 | `10 × 32` 位，描述符像素候选。 |
| `i_y_candidate` | 输入 | `10 × p_coord_width` 位，描述符输入行候选。 |
| `i_incoming_address` | 输入 | 32 位，描述符地址参考值。 |
| `i_incoming_pixel` | 输入 | 32 位，描述符像素参考值。 |
| `i_incoming_y` | 输入 | `p_coord_width` 位，描述符输入行参考值。 |
| `i_cache_address_reference` | 输入 | 32 位，缓存地址参考值。 |
| `i_next_tap_address` | 输入 | 32 位，下一核位置地址。 |
| `i_next_row_address` | 输入 | 32 位，下一输出行地址。 |
| `i_stream_address` | 输入 | 32 位，连续输出下一地址。 |
| `i_address` | 输入 | 32 位，当前运行地址。 |
| `i_pixel` | 输入 | `3 × 32` 位，下一行、下一核位置及当前像素。 |
| `i_y` | 输入 | `3 × p_coord_width` 位，对应三个运行位置的输入行。 |
| `i_epoch_sum` | 输入 | `4 × 32` 位，四种来源的通道偏移和值，尚未按元素字节数和缓存行大小换算。 |
| `i_short_pixel` | 输入 | 1 位，按窗口粒度缩放像素索引。 |
| `i_index_shift` | 输入 | 5 位，窗口索引右移量。 |
| `i_index_valid` | 输入 | 1 位，当前配置支持窗口索引。 |
| `i_next_position` | 输入 | 1 位，描述符复用下一窗口。 |
| `i_next_tile` | 输入 | 1 位，描述符紧随当前空间分块。 |
| `i_row_wrap` | 输入 | 1 位，输出列推进时换行。 |
| `i_window_y` | 输入 | 16 位，已保存下一窗口输出行。 |
| `i_output_y` | 输入 | 32 位，当前输出行。 |
| `o_cache_address` | 输出 | 32 位，当前缓存请求地址。 |
| `o_request_address` | 输出 | 32 位，进入请求寄存器的地址。 |
| `o_request_y` | 输出 | `p_coord_width` 位有符号数，请求对应输入行。 |
| `o_output_y` | 输出 | 32 位，请求对应输出进度。 |
| `o_index` | 输出 | 32 位，请求窗口索引。 |
| `o_request_pixel` | 输出 | 32 位，请求未缩放像素。 |
| `o_epoch` | 输出 | 32 位，请求所读通道数据的分段编号。 |
| `o_index_valid` | 输出 | 1 位，窗口索引有效。 |

缓存地址来源由 `conv_im2col_address_sources` 选择；保存地址在 `i_row_metadata` 有效时优先选择为下一输出行准备的地址。索引与输入行号由 `conv_im2col_request_index` 共同选择。短像素模式将像素编号按 `i_index_shift` 右移，合并为缓存索引，并把通道分段编号设为 0；其余情况将通道偏移按每元素字节数及 `p_line_bytes` 换算为分段编号。输出行号按所选描述对应的位置取得；进入下一输出行时加一。未知输入使用源码中的参考选择表达式。

下表按优先顺序列出 `o_epoch` 的来源；短像素模式下分段编号为零。

| 选择条件 | 非短像素模式下的通道分段编号来源 |
|---|---|
| `i_descriptor` | 根据 `i_next_position` 选择描述符的通道和值候选。 |
| 否则，`i_row_metadata` | `i_epoch_sum[1]`。 |
| 否则，`i_tap` | `i_configuration.group_offset`。 |
| 否则，`i_stream` | `i_epoch_sum[3]`。 |
| 以上条件均不成立 | `i_epoch_sum[2]`。 |

所选通道值先按 `i_configuration.input_s16` 左移，再按缓存行字节数右移，得到分段编号。请求地址、像素索引和输入行号分别按各自选择条件形成。

## `conv_im2col_request_index`

源文件：[`conv_im2col_request_index.sv`](../../../rtl/npu/conv/im2col/request/context/conv_im2col_request_index.sv)。组合选择描述符及运行像素和输入行，并生成窗口索引。

| 信号 | 方向 | 含义 |
|---|---|---|
| `i_short_pixel` | 输入 | 1 位，选择按窗口粒度缩放。 |
| `i_index_shift` | 输入 | 5 位，窗口索引右移量。 |
| `i_descriptor` | 输入 | 1 位，选择描述符候选。 |
| `i_row` | 输入 | 1 位，选择下一输出行。 |
| `i_tap` | 输入 | 1 位，选择下一核位置。 |
| `i_incoming_select` | 输入 | 10 位，描述符来源选择。 |
| `i_incoming_pixel` | 输入 | `10 × 32` 位，描述符像素候选。 |
| `i_incoming_y` | 输入 | `10 × p_coord_width` 位，描述符输入行候选。 |
| `i_saved_pixel` | 输入 | 32 位，已准备描述符像素。 |
| `i_running_pixel` | 输入 | `3 × 32` 位，下一行、下一核位置及当前像素。 |
| `i_running_y` | 输入 | `3 × p_coord_width` 位，三个运行位置的输入行坐标。 |
| `i_current_index` | 输入 | 32 位，当前窗口索引。 |
| `o_incoming_index` | 输出 | 32 位，描述符窗口索引。 |
| `o_request_index` | 输出 | 32 位，当前请求窗口索引。 |
| `o_request_pixel` | 输出 | 32 位，当前请求未缩放像素。 |
| `o_request_y` | 输出 | `p_coord_width` 位，请求输入行。 |

组合描述符或预览模式下先归并十个候选，再从描述符、行、核位置及当前候选中选择；短像素模式按移位量缩放像素。寄存描述符且关闭预览时，描述符索引取 `i_saved_pixel`，运行候选按行、核、当前优先次序选择。模块没有内部寄存器。
