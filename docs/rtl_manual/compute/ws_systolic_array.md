# `ws_systolic_array`

## 阵列行列与数据连接

以下以 `SIZE=3` 为例。第一个视图按实际行列位置排列计算单元，绿色箭头表示部分和沿同一列从上向下传播。

![计算单元行列和部分和](../figures/compute/array-grid-detail.png)

图源：[Draw.io](../figures/compute/array-grid-detail.drawio)；矢量图：[SVG](../figures/compute/array-grid-detail.svg)。

以下三个视图按传输路径展开同一组单元。激活输入在跨行时改变列号；例如 `data_in[0]` 依次进入 `PE[0,0]`、`PE[1,2]` 和 `PE[2,1]`。图中的 `wrap` 表示列号由 0 回绕到 2。权重和部分和沿同一列传播，最后一行的部分和送至对应 `sum_out`。

![激活数据连接](../figures/compute/array-detail-data.png)

![部分和连接](../figures/compute/array-detail-sums.png)

![权重输入连接](../figures/compute/array-detail-weights.png)

三个视图的可编辑图源：[Draw.io](../figures/compute/array-detail.drawio)；矢量图：[激活](../figures/compute/array-detail-data.svg)、[部分和](../figures/compute/array-detail-sums.svg)、[权重](../figures/compute/array-detail-weights.svg)。

参数默认值：`SIZE=16`、`DATA_IN_WIDTH=16`、`WEIGHT_WIDTH=16`、`ACC_WIDTH=32`、`p_exchange_weights=1`。

| 端口 | 方向 | 位宽及数组 | 功能 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 权重相位低有效复位。 |
| `weight_commit` | 输入 | 1 | 提交权重块。 |
| `store_weight_req` | 输入 | 1 | 装载权重。 |
| `weight_in` | 输入 | signed `WEIGHT_WIDTH` × `SIZE` | 逐列权重。 |
| `data_in` | 输入 | signed `DATA_IN_WIDTH` × `SIZE` | 激活向量。 |
| `sum_in` | 输入 | signed `ACC_WIDTH` × `SIZE` | 初始累加值。 |
| `sum_out` | 输出 | signed `ACC_WIDTH` × `SIZE` | 阵列结果。 |

阵列的 `weight_in[SIZE]`、`data_in[SIZE]` 和 `sum_in[SIZE]` 分别提供逐列权重、输入及累加初值，`sum_out[SIZE]` 输出最后一行的乘加结果。第一行的第 `column` 个单元接收对应输入列；后续第 `row` 行的第 `column` 个单元接收上一行 `(column+1)%SIZE` 列的激活，以及上一行同列的权重与部分和。`SIZE=1` 时只有第一行。每个单元寄存输入数据和部分和，乘加结果由寄存后的值组合产生，数据和部分和经过 `SIZE` 个单元寄存边界。

`store_weight_req` 允许权重沿各列逐行装载，行装载资格由权重选择相位决定。`weight_commit` 翻转新输入的权重选择，相位逐行传递，允许活动权重和预取权重配合后续权重装载。`rst_n` 清除或恢复阵列的权重选择相位；单元数据和权重寄存器本身没有复位。`compute_core` 将 `p_exchange_weights` 设为 0。

## 权重装载与提交

![权重装载与逐行提交](../figures/compute/weight-load-detail.png)

图源：[Draw.io](../figures/compute/weight-load-detail.drawio)；矢量图：[SVG](../figures/compute/weight-load-detail.svg)。

图示采用 `SIZE=3`、固定列 `c`，初始权重相位已稳定，`rst_n=1`。在没有提交的连续三个时钟上升沿，保持 `store_weight_req=1`，依次输入 `W2`、`W1`、`W0`，则第 0、1、2 行的预取权重依次为 `W0`、`W1`、`W2`。每行只接收上一行同列的预取寄存器输出，输入次序由加载端提供。

随后停止装载，在 `clk` 上升沿 `E0` 采样 `weight_commit=1`，并在后续上升沿保持 `weight_commit=0`。第 0 行在 `E0` 提交，后续两行分别在 `E1`、`E2` 提交；下方箭头表示由 `row_weight_select` 传播的提交相位。各行的 `row_commit_weight` 由当前输入相位与已保存的 `row_buffer_phase` 比较产生。该示例描述同列装载与逐行提交，具体矩阵元素的排列由上游输入数据决定。

## 两行阵列时序示例

示例采用 `SIZE=2`，寄存器在时钟上升沿同步采样。

![两行阵列时序](../figures/compute/timing/array-two-rows.png)

时序文件：[JSON5](../figures/compute/timing/array-two-rows.json5) · [SVG](../figures/compute/timing/array-two-rows.svg) · [PNG](../figures/compute/timing/array-two-rows.png) · [HTML](../figures/compute/timing/array-two-rows.html)。
