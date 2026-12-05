# `ws_systolic_cell`

## 计算单元的数据通路

![计算单元双权重寄存器、乘加与逐行控制](../figures/compute/systolic-cell-control.png)

图源：[Draw.io](../figures/compute/systolic-cell-control.drawio)；矢量图：[SVG](../figures/compute/systolic-cell-control.svg)。

图示为 `compute_core` 实际采用的 `p_exchange_weights=0`。`weight_prefetch` 保存预取权重并向下一行传递，`weight_active` 保存当前乘法使用的权重。紫色箭头表示使能：阵列将全局 `store_weight_req` 与本行 `row_load_enable` 相与后连接单元的装载输入，并将本行 `row_commit_weight` 连接至 `commit_weight`。图中 `Lr` 和 `Cr` 分别表示这两个行控制信号。[逐行权重控制图](../figures/compute/systolic-row-control.png)按四个上升沿展示空间位置，同一行各列同时写入或提交。

`data_reg` 与 `sum_reg` 在每个 `clk` 上升沿采样各自输入；`weight_active` 在 `commit_weight` 有效的上升沿采样 `weight_prefetch`。乘法、加法及结果截取形成组合通路，`sum_out` 直接取组合结果的低 `ACC_WIDTH` 位。`data_out` 直接连接 `data_reg`，`weight_out` 直接连接 `weight_prefetch`。本单元没有复位端口。

## 权重寄存器更新

![预取权重数据选择](../figures/compute/cell-weight-select.png)

图源：[Draw.io](../figures/compute/cell-weight-select.drawio)；矢量图：[SVG](../figures/compute/cell-weight-select.svg)。图示预取寄存器的数据输入选择，写入时机由下文的写使能决定。

`weight_prefetch` 的写使能为 `store_weight_req || (p_exchange_weights && commit_weight)`。启用交换时，`store_weight_req` 优先选择 `weight_in`；否则选择旧的 `weight_active`。关闭交换时，预取寄存器的数据输入为 `weight_in`。同一上升沿同时更新两个寄存器时，各自使用边沿前的值。

参数默认值：`DATA_IN_WIDTH=16`、`WEIGHT_WIDTH=8`、`ACC_WIDTH=32`、`p_exchange_weights=1`。

| 端口 | 方向 | 位宽 | 功能 |
|---|---|---|---|
| `clk` | 输入 | 1 | 工作时钟。 |
| `commit_weight` | 输入 | 1 | 提交预取权重。 |
| `store_weight_req` | 输入 | 1 | 装载权重。 |
| `weight_in` | 输入 | signed `WEIGHT_WIDTH` | 预取权重输入。 |
| `data_in` | 输入 | signed `DATA_IN_WIDTH` | 激活输入。 |
| `sum_in` | 输入 | signed `ACC_WIDTH` | 部分和输入。 |
| `data_out` | 输出 | signed `DATA_IN_WIDTH` | 寄存后的激活。 |
| `weight_out` | 输出 | signed `WEIGHT_WIDTH` | 预取权重输出。 |
| `sum_out` | 输出 | signed `ACC_WIDTH` | 乘加结果。 |

`data_in`、`weight_in` 和 `sum_in` 为有符号输入；`data_out` 为寄存后的激活，`weight_out` 为预取权重，`sum_out` 为 `data_reg * weight_active + sum_reg` 的低 `ACC_WIDTH` 位。每个上升沿寄存激活和部分和；`commit_weight` 有效时把原有预取权重写入活动权重。`store_weight_req` 有效时写入 `weight_in`；当 `p_exchange_weights=1` 且仅提交权重时，旧活动权重写回预取寄存器。装载与提交同时有效时，预取寄存器接收 `weight_in`，活动寄存器接收原预取值。模块没有复位及有效握手端口。

## 权重装载时序示例

示例采用 `p_exchange_weights=0`，寄存器在时钟上升沿同步采样。

![单元权重装载时序](../figures/compute/timing/cell-weight-load.png)

时序文件：[JSON5](../figures/compute/timing/cell-weight-load.json5) · [SVG](../figures/compute/timing/cell-weight-load.svg) · [PNG](../figures/compute/timing/cell-weight-load.png) · [HTML](../figures/compute/timing/cell-weight-load.html)。
