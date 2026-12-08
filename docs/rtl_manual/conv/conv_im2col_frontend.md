# `conv_im2col_frontend`

im2col 表示按卷积窗口将输入组织成矩阵行列；隐式展开按需要计算地址并读取样本，无须保存完整展开矩阵。INT8 和 INT16 分别表示 8 位和 16 位有符号整数。

[卷积模块总览](../conv.md)

## 功能与时序

前端接收卷积配置与分块描述符，计算窗口的输入位置，通过缓存读取张量数据，并输出校正后的有符号 16 位数据。直接例化包括 `u_geometry`、`u_descriptor`、`u_stream`、`u_prefetch`、`u_request_pipeline` 和 `u_cache`；其中 `u_cache` 为 `conv_read_cache`，其实现位于本目录以外。

当前 NPU 顶层将前端配置为 `LANES=16`，缓存一次返回 128 位数据，可覆盖 16 个 INT8 通道。矩阵路径通过宽通道使能选择 16 通道输出或较窄输出，窗口入口使用宽输出。NHWC 的通道块地址、正式请求、两层命中及具体数据排列见[多通道读取专题](../design/nhwc-read-path.md)。本章的两通道小型算例用于展示补零和矩阵排列。

配置在 `cfg_valid && cfg_ready` 时接收，分块在 `tile_valid && tile_ready` 时接收，输出在 `wr_valid && wr_ready` 时传输。`REGISTER_DESCRIPTOR`、`REGISTER_ROW_ADDRESS` 和 `REGISTER_CACHE_REQUEST` 决定相应寄存边界；缓存响应深度由 `CACHE_RESPONSE_DEPTH` 指定，因此不同参数设置的周期数应依对应配置分析。

### 配置与分块接收

![配置与分块接收流程](../figures/conv/frontend-config-flow.png)

图源：[Draw.io](../figures/conv/frontend-config-flow.drawio) · [SVG](../figures/conv/frontend-config-flow.svg)。

配置接收后进行参数检查。分块描述符的接收与提交由 `REGISTER_DESCRIPTOR` 所选路径决定：直接路径可在接收时提交，寄存路径可先保存描述符，再在满足提交条件时提交。描述符无效时前端记录分块错误。

### 当前样本的来源

![当前样本的来源选择流程](../figures/conv/frontend-source-flow.png)

图源：[Draw.io](../figures/conv/frontend-source-flow.drawio) · [SVG](../figures/conv/frontend-source-flow.svg)。

前端根据分块起始位置和运行上下文计算或复用输入坐标。`p` 表示输出图展平后的位置，`q` 表示当前窗口中的卷积核位置及组内通道。前端由二者求出本次输入采样坐标 `(iy,ix)`。

#### 位置有效指哪一个位置

普通地址计算路径中的 `address_position_valid` 表示：当前采样坐标位于输入图内，并且当前 `q` 属于有效累加范围。它连接到运行控制的 `i_position_valid`。对于已知的坐标值，判断条件为：

```text
0 <= iy < input_h
0 <= ix < input_w
q_current < reduction_len
reduction_len = kernel_h × kernel_w × group_c
```

三项同时成立时，可以采用实际输入样本。RTL 逐轴检查坐标高位全为零、低 16 位小于输入尺寸，并用 33 位无符号比较检查 `q_current`。负坐标以及超过输入尺寸的坐标均不能通过检查。

例如，输入为 `5×5×8`、INT8，`group_c=8`、`group_offset=0`、`input_base=0x1000`；卷积核为 `3×3`，步长和膨胀系数均为 1，不补零，输出为 `3×3`。`p=4` 对应输出 `(1,1)`；`q=43` 对应核位置 `(1,2)` 和通道 3，采样坐标为 `(2,3)`。`2<5`、`3<5`、`43<72` 均成立，因此本次读取输入像素 13 的通道 3。其字节地址为 `0x1000+13×8+3=0x106B`，完整排列见[像素、通道和缓存行内字节](../design/window-cache-reuse.md#2-从图像位置找到内存中的字节)。

各类有效信息分别描述不同对象：

| 信息 | 判断对象和条件 | 对取数或输出的作用 |
| --- | --- | --- |
| 分块描述合法 | `tile_rows` 非零且不超过 `SIZE`，列数不超过 `SIZE`，`tile_q0 < reduction_len`，`tile_p0+tile_rows <= output_h×output_w`；`tile_cols=0` 表示 `SIZE` 列。 | 决定提交项是否有效；无效提交产生分块错误。`q` 分块的尾部允许包含补零位置。 |
| 采样位置有效 `address_position_valid` | 输入 `(iy,ix)` 在图内，并且 `q_current < reduction_len`。 | 决定当前元素使用实际输入还是零值。 |
| 本拍输出有效 `wr_valid` | 运行状态允许输出；等待缓存字时还要求成功返回。 | 与 `wr_ready` 一起确认本拍传输。 |
| 各输出通道有效 `wr_mask` | 按分块剩余列、当前传输的有效列、数据字边界及窄输出等条件产生；正常取数还检查组内通道范围，末尾补零时允许分块需要的通道有效。 | 置位的输出通道接收本拍样本，包含需要的补零样本。 |
| 缓存行有效位 `V` | 该行数据已成功填充且未被清除，查询时还检查填充占用和完整标签。 | 决定缓存行能否参与命中。 |

输入采样坐标越界或 `q` 超出有效累加范围时，前端进入零值输出状态，为需要的输出通道产生 16 位零，不对零值加 `input_offset`；仍通过 `wr_valid && wr_ready` 交付。快速描述符路径可使用已经准备的补零和缓存字匹配结果。需要实际输入时，前端先复用已保存的数据字，其余情况准备缓存读取请求。

### 缓存请求与响应

![缓存请求与响应流程](../figures/conv/frontend-request-flow.png)

图源：[Draw.io](../figures/conv/frontend-request-flow.drawio) · [SVG](../figures/conv/frontend-request-flow.svg)。

图中展示启用请求寄存、普通需求读取且没有提前发出或取消请求时的过程。运行控制使用 `cache_req_ready` 判断请求步骤是否可以继续；缓存端口在 `cache_port_valid && cache_port_ready` 时接收正式请求。`cache_rsp_valid && cache_rsp_ready` 表示响应被接收。成功响应可以同时供输出格式化使用；等待输出接收时，响应接收条件受 `wr_ready` 控制。失败响应按照错误处理条件接收并记录错误。

`u_formatter` 根据字内偏移提取样本：INT8 数据加输入偏移后扩展为有符号 16 位，INT16 数据直接作为有符号 16 位样本输出。数据字选择、样本提取和校正均为组合计算。

### 输出接收与位置推进

![输出接收与位置推进流程](../figures/conv/frontend-output-flow.png)

图源：[Draw.io](../figures/conv/frontend-output-flow.drawio) · [SVG](../figures/conv/frontend-output-flow.svg)。

图中表示正常运行且没有描述符上下文覆盖时的输出推进。`wr_valid && wr_ready` 为输出接收事件；当 `wr_last` 同时有效时，前端产生分块完成脉冲。未到分块末尾时，控制逻辑依次检查 `chunk_reaches_end`、`past_active_q || !active_after_chunk` 和 `group_end_o_equal`，决定推进行、输出零值、推进卷积核位置或继续组内通道。输出未被接收时，当前运行传输保持等待。

流程图按功能说明动作与判断；相邻框可以属于同一周期的组合计算，也可以跨越寄存阶段。缓存的响应队列、提前请求以及描述符重叠处理依参数和运行条件工作。

## 输入图像与展开矩阵

### 输入样本的复用

下图中，输入为 `3×3×2`，两个通道依次取 INT8 样本值 1 至 18；`group_c=2`、`group_offset=0`、`input_offset=0`。卷积核为 `2×2`、步长为 1、膨胀率为 1，上方和左侧填充各为 1，并显式给定输出尺寸 `2×2`。图中依次展示输入、`p=0` 和 `p=3` 的窗口及逻辑展开矩阵。黄色单元表示填充值零，绿色数字 1 表示输入 `(iy,ix,ch)=(0,0,0)` 的样本在四个输出窗口中对应的矩阵元素；实际存储访问由缓存状态和请求控制决定。

![输入样本、滑窗填充与展开矩阵复用](../figures/conv/im2col-data-reuse.png)

图源：[Draw.io](../figures/conv/im2col-data-reuse.drawio) · [SVG](../figures/conv/im2col-data-reuse.svg)。

为一个输出通道选取按 `q=0…7` 排列的 INT8 权重 `[1,0,0,1,1,0,0,1]`，偏置为 0。`p=3` 的输入行为 `[1,2,3,4,7,8,9,10]`，对应乘积为 `[1,0,0,4,7,0,0,10]`，量化前累加结果为 22。按相同权重计算四个位置，得到 `[[2,5],[10,22]]`。下图展示输入窗口和权重的核位置、通道与逐项乘积；图中排列表示数学关系，不表示时钟周期。

![卷积窗口与权重逐项乘加示例](../figures/conv/conv-dot-product-example.png)

图源：[Draw.io](../figures/conv/conv-dot-product-example.drawio) · [SVG](../figures/conv/conv-dot-product-example.svg)。

### 步长为 2 的索引示例

下例配置 `input_h=input_w=3`、`input_c=group_c=2`、`group_offset=0`、`kernel_h=kernel_w=2`、`stride_h=stride_w=2`、`dilation_h=dilation_w=1`、`pad_top=pad_left=1`，并显式给定 `output_h=output_w=2`。输入格式为 INT8，`input_offset=0`。图中数字是有效样本相对 `input_base` 的字节偏移，`Z` 表示填充后输出零。

![卷积核滑窗示例](../figures/conv/im2col-window-example.png)

图源：[Draw.io](../figures/conv/im2col-window-example.drawio) · [SVG](../figures/conv/im2col-window-example.svg)。图中分别展示输出位置 `p=0` 和 `p=3` 的窗口；其余两个位置列于下方矩阵。

![输入图像与展开矩阵的索引示例](../figures/conv/im2col-index-example.png)

图源：[Draw.io](../figures/conv/im2col-index-example.drawio) · [SVG](../figures/conv/im2col-index-example.svg)。

矩阵的行 `p` 表示输出空间位置，列 `q` 表示累加位置。每个卷积核位置内通道先变化，随后是核列、核行；图中绿色单元对应 `p=3, q=5`，取输入坐标 `(iy,ix)=(2,1)` 的通道 1。配置中的输出尺寸由上游提供。图为逻辑矩阵视图，实际传输以分块描述符、输出通道掩码及 `wr_valid && wr_ready` 为准；例如可用 `tile_p0=0`、`tile_q0=0`、`tile_rows=4`、`tile_cols=8` 描述本例的完整范围。

## 逐信号接口

来源：`rtl/npu/conv/im2col/conv_im2col_frontend.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 前端和缓存接口的工作时钟。 |
| `rst_n` | 输入 | `1` | 低有效异步复位。 |
| `cfg_valid` | 输入 | `1` | 卷积配置有效。 |
| `cfg_ready` | 输出 | `1` | 前端能够接收卷积配置。 |
| `cfg` | 输入 | `$bits(conv_im2col_pkg::conv_cfg_t)` | 卷积几何、格式和地址配置。 |
| `cfg_sched_r` | 输入 | `[31:0]` | 预测器使用的空间行方向每组复用的矩阵块数。 |
| `cfg_sched_groups` | 输入 | `[31:0]` | 预测器使用的遍历调度分组总数。 |
| `tile_valid` | 输入 | `1` | 输入分块描述符有效。 |
| `tile_ready` | 输出 | `1` | 前端能够接收分块描述符。 |
| `tile_p0` | 输入 | `[31:0]` | 分块首个输出位置索引。 |
| `tile_q0` | 输入 | `[31:0]` | 分块首个累加位置索引。 |
| `tile_rows` | 输入 | `[RW-1:0]` | 分块包含的输出行数。 |
| `tile_cols` | 输入 | `[RW-1:0]` | 零值选择完整的 SIZE 列。 |
| `tile_slot` | 输入 | `[SLOT_W-1:0]` | 分块写入的目标存储槽。 |
| `tile_group` | 输入 | `[31:0]` | 分块所属的通道组索引。 |
| `tile_narrow` | 输入 | `1` | 使用窄通道输出格式。 |
| `wr_valid` | 输出 | `1` | 当前校正数据输出有效。 |
| `wr_ready` | 输入 | `1` | 目标存储能够接收当前输出。 |
| `wr_slot` | 输出 | `[SLOT_W-1:0]` | 当前输出的目标存储槽。 |
| `wr_row` | 输出 | `[CW-1:0]` | 当前输出的分块行索引。 |
| `wr_col` | 输出 | `[CW-1:0]` | 当前输出的首个列索引。 |
| `wr_data` | 输出 | `[15:0]；数组 [LANES]` | 各写入通道的有符号校正数据。 |
| `wr_mask` | 输出 | `[LANES-1:0]` | 各写入通道的有效位。 |
| `tile_done` | 输出 | `1` | 分块输出完成脉冲。 |
| `tile_error` | 输出 | `1` | 当前分块错误脉冲。 |
| `error` | 输出 | `1` | 配置或运行过程中保存的累计错误。 |
| `busy` | 输出 | `1` | 前端仍有配置或运行任务。 |
| `wr_last` | 输出 | `1` | 当前输出为分块最后一次传输。 |
| `arvalid` | 输出 | `1` | AXI 读地址请求有效。 |
| `arready` | 输入 | `1` | AXI 读地址请求可被接收。 |
| `araddr` | 输出 | `[31:0]` | AXI 读突发的起始字节地址。 |
| `arlen` | 输出 | `[7:0]` | AXI 读突发拍数减一。 |
| `arsize` | 输出 | `[2:0]` | AXI 每拍传输的字节数编码。 |
| `arburst` | 输出 | `[1:0]` | AXI 读突发地址递增类型。 |
| `rvalid` | 输入 | `1` | AXI 读返回数据有效。 |
| `rready` | 输出 | `1` | 前端能够接收 AXI 读返回数据。 |
| `rdata` | 输入 | `[BUS_WIDTH-1:0]` | AXI 读返回数据。 |
| `rresp` | 输入 | `[1:0]` | AXI 读返回状态。 |
| `rlast` | 输入 | `1` | AXI 读突发的最后一拍。 |
