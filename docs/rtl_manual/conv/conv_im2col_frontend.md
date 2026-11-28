# `conv_im2col_frontend`

[卷积模块总览](../conv.md)

![隐式 im2col 前端的主要请求路径](../figures/conv/im2col-frontend.png)

[Draw.io 图源](../figures/conv/im2col-frontend.drawio)

## 功能与时序

前端接收卷积配置与分块描述符，计算窗口的输入位置，通过缓存读取张量数据，并输出校正后的有符号 16 位数据。直接例化包括 `u_geometry`、`u_descriptor`、`u_stream`、`u_prefetch`、`u_request_pipeline` 和 `u_cache`；其中 `u_cache` 为 `conv_read_cache`，其实现位于本目录以外。



配置在 `cfg_valid && cfg_ready` 时接收，分块在 `tile_valid && tile_ready` 时接收，输出在 `wr_valid && wr_ready` 时传输。`REGISTER_DESCRIPTOR`、`REGISTER_ROW_ADDRESS` 和 `REGISTER_CACHE_REQUEST` 决定相应寄存边界；缓存响应深度由 `CACHE_RESPONSE_DEPTH` 指定，因此不同参数设置的周期数应依对应配置分析。

## 输入图像与展开矩阵

### 输入样本的复用

下图中，输入像素的两个通道依次取 INT8 样本值 1 至 18，`input_offset=0`，卷积核为 `2×2`、步长为 1、膨胀率为 1，上方和左侧填充各为 1，并显式给定输出尺寸 `2×2`。黄色单元表示填充值零，绿色单元表示输入 `(iy,ix,ch)=(0,0,0)` 的样本值 1 在四个输出窗口中分别对应的矩阵元素；实际存储访问由缓存状态和请求控制决定。

![输入样本、滑窗填充与展开矩阵复用](../figures/conv/im2col-data-reuse.png)

图源：[Draw.io](../figures/conv/im2col-data-reuse.drawio) · [SVG](../figures/conv/im2col-data-reuse.svg)。

### 步长为 2 的索引示例

下例配置 `input_h=input_w=3`、`input_c=group_c=2`、`group_offset=0`、`kernel_h=kernel_w=2`、`stride_h=stride_w=2`、`dilation_h=dilation_w=1`、`pad_top=pad_left=1`，并显式给定 `output_h=output_w=2`。输入格式为 INT8，`input_offset=0`。图中数字是有效样本相对 `input_base` 的字节偏移，`Z` 表示填充后输出零。

![卷积核滑窗示例](../figures/conv/im2col-window-example.png)

图源：[Draw.io](../figures/conv/im2col-window-example.drawio) · [SVG](../figures/conv/im2col-window-example.svg)。图中分别展示输出位置 `p=0` 和 `p=3` 的窗口；其余两个位置列于下方矩阵。

![输入图像与展开矩阵的索引示例](../figures/conv/im2col-index-example.png)

图源：[Draw.io](../figures/conv/im2col-index-example.drawio) · [SVG](../figures/conv/im2col-index-example.svg)。

矩阵的行 `p` 表示输出空间位置，列 `q` 表示归约位置。每个卷积核位置内通道先变化，随后是核列、核行；图中绿色单元对应 `p=3, q=5`，取输入坐标 `(iy,ix)=(2,1)` 的通道 1。配置中的输出尺寸由上游提供。图为逻辑矩阵视图，实际传输以分块描述符、输出通道掩码及 `wr_valid && wr_ready` 为准；例如可用 `tile_p0=0`、`tile_q0=0`、`tile_rows=4`、`tile_cols=8` 描述本例的完整范围。

## 逐信号接口

来源：`rtl/npu/conv/im2col/conv_im2col_frontend.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 前端和缓存接口的工作时钟。 |
| `rst_n` | 输入 | `1` | 低有效异步复位。 |
| `cfg_valid` | 输入 | `1` | 卷积配置有效。 |
| `cfg_ready` | 输出 | `1` | 前端能够接收卷积配置。 |
| `cfg` | 输入 | `$bits(conv_im2col_pkg::conv_cfg_t)` | 卷积几何、格式和地址配置。 |
| `cfg_sched_r` | 输入 | `[31:0]` | 调度上下文中的归约长度。 |
| `cfg_sched_groups` | 输入 | `[31:0]` | 调度上下文中的通道组数。 |
| `tile_valid` | 输入 | `1` | 输入分块描述符有效。 |
| `tile_ready` | 输出 | `1` | 前端能够接收分块描述符。 |
| `tile_p0` | 输入 | `[31:0]` | 分块首个输出位置索引。 |
| `tile_q0` | 输入 | `[31:0]` | 分块首个归约位置索引。 |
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
