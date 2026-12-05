# `ws_systolic_array`

## 阵列行列与数据连接

下图以 `SIZE=4` 展示四行四列的方形网格，各计算单元保持实际行列位置。阵列默认规模为 `SIZE=16`，连接规则相同。

图中的 PE 表示执行乘法和累加的计算单元，`PE[r,c]` 表示第 `r` 行、第 `c` 列的单元。

![脉动阵列的输入、权重和部分和连接](../figures/compute/systolic-grid.png)

图源：[Draw.io](../figures/compute/systolic-grid.drawio)；矢量图：[SVG](../figures/compute/systolic-grid.svg)。

三种箭头分别表示以下连接：

- **蓝色输入数据**：`data_in[c]` 进入第 0 行；此后 `PE[r,c]` 的寄存数据送至下一行 `(c-1+SIZE)%SIZE` 列。四行示例中，输入 0 依次经过 `PE[0,0]`、`PE[1,3]`、`PE[2,2]` 和 `PE[3,1]`。
- **黑色预取权重**：`weight_in[c]` 从第 0 行进入，沿同一列传递至下一行的预取寄存器；实际写入受本行装载使能控制。
- **灰色部分和**：`sum_in[c]` 提供初值，各行沿同一列累加，最后一行输出 `sum_out[c]`。

图中编号相同的圆端点表示同一条内部连线，用于表示第 0 列到下一行末列的回绕。每经过一个计算单元，输入数据和进入本单元的部分和各寄存一次。

设原始权重矩阵为 `B`，物理单元 `PE[r,c]` 的工作权重采用 `B[(r+c)%SIZE][c]` 排列。装载端按物理行号从最后一行到第 0 行依次送入各列权重，完成预取后再提交，各输入列在同一上升沿进入第 0 行。

## 双权重寄存器与逐行启用

![预取权重、工作权重和逐行使能](../figures/compute/systolic-cell-control.png)

图源：[Draw.io](../figures/compute/systolic-cell-control.drawio)；矢量图：[SVG](../figures/compute/systolic-cell-control.svg)。

每个单元包含 `weight_prefetch` 和 `weight_active` 两个权重寄存器。预取寄存器保存装载数据，并向下一行输出；工作寄存器提供当前乘法使用的权重。`compute_core` 使用 `p_exchange_weights=0`。提交与装载在同一上升沿有效时，工作寄存器接收边沿前的预取值，预取寄存器同时接收新输入。

图中 `Lr` 对应第 `r` 行的 `row_load_enable`，`Cr` 对应 `row_commit_weight`，同一行各列共享这两个控制条件。单元的实际装载使能为 `store_weight_req && row_load_enable`，提交输入 `commit_weight` 连接本行的 `row_commit_weight`。

下图每幅快照均显示同一个 4×4 物理阵列，图内行号和列号表示计算单元的位置；E0 至 E3 表示四个依次发生的时钟上升沿。同一物理行的四个单元共用使能，整行同步更新，各列写入自己的权重数值。

![四个上升沿中整行写入、提交和保持的空间位置](../figures/compute/systolic-row-control.png)

图源：[Draw.io](../figures/compute/systolic-row-control.drawio)；矢量图：[SVG](../figures/compute/systolic-row-control.svg)。

示例采用 `rst_n=1`、初始各行选择相位均为 0、当前权重块已完成预取的条件。在 E0 发出一次 `weight_commit`，并持续装载下一块权重。上半部分的紫色行在对应上升沿写入预取权重；下半部分的深紫色行在该上升沿提交到工作权重寄存器，浅紫色行保持此前已经提交的工作权重。E0 至 E3 依次提交第 0 至第 3 行，同时逐行开放下一块的预取。

`rst_n` 控制阵列的权重选择相位；单元在每个上升沿采样输入数据和部分和，两个权重寄存器分别按装载与提交使能更新。

四行控制及矩阵结果通过[实际 RTL 仿真](../../../verif/environment/cases/timing_examples/systolic_array/run.py)检查，逐行使能记录见 [control.csv](../../../build/systolic_diagram_review/control.csv)。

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

`store_weight_req` 允许权重沿各列逐行装载，每行是否允许装载由权重选择相位决定。`weight_commit` 翻转新输入的权重选择，相位逐行传递，允许活动权重和预取权重配合后续权重装载。`rst_n` 清除或恢复阵列的权重选择相位；计算单元的数据寄存器和权重寄存器本身没有复位。`compute_core` 将 `p_exchange_weights` 设为 0。

## 权重装载与提交

![权重装载与逐行提交](../figures/compute/weight-load-detail.png)

图源：[Draw.io](../figures/compute/weight-load-detail.drawio)；矢量图：[SVG](../figures/compute/weight-load-detail.svg)。

图示采用 `SIZE=3`、固定列 `c`，初始权重相位已稳定，`rst_n=1`。在没有提交的连续三个时钟上升沿，保持 `store_weight_req=1`，依次输入 `W2`、`W1`、`W0`，则第 0、1、2 行的预取权重依次为 `W0`、`W1`、`W2`。每行只接收上一行同列的预取寄存器输出，输入次序由加载端提供。

随后停止装载，在 `clk` 上升沿 `E0` 采样 `weight_commit=1`，并在后续上升沿保持 `weight_commit=0`。第 0 行在 `E0` 提交，后续两行分别在 `E1`、`E2` 提交；下方箭头表示由 `row_weight_select` 传播的提交相位。各行的 `row_commit_weight` 由当前输入相位与已保存的 `row_buffer_phase` 比较产生。该示例描述同列装载与逐行提交，具体矩阵元素的排列由上游输入数据决定。

## 两行阵列时序示例

示例采用 `SIZE=2`，寄存器在时钟上升沿同步采样。

![两行阵列时序](../figures/compute/timing/array-two-rows.png)

时序文件：[JSON5](../figures/compute/timing/array-two-rows.json5) · [SVG](../figures/compute/timing/array-two-rows.svg) · [PNG](../figures/compute/timing/array-two-rows.png) · [HTML](../figures/compute/timing/array-two-rows.html)。
