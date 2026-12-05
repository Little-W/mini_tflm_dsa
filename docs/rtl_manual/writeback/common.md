# 公共容量判断和行存储

![存储体容量比较方式](../figures/writeback/watermark-mode-flow.png)

图源：[watermark-mode-flow.drawio](../figures/writeback/watermark-mode-flow.drawio)。预计算阈值由参数 `p_precomputed_threshold` 选择；不使用预计算阈值时，`p_banks > 0 && p_count_width >= $clog2(p_banks+1)` 选择并行比较，否则使用窄计数实现。图中判断和输出均为组合逻辑。

![并行容量比较的输出选择](../figures/writeback/watermark-reserve-flow.png)

图源：[watermark-reserve-flow.drawio](../figures/writeback/watermark-reserve-flow.drawio)。图中的占用表示已完成存储体数量加上部分写入标志。预留量为零时按一个存储体计算；预留量达到或超过存储体总数时，只要已有完整或部分写入的存储体就输出 `o_full=1`，计数回绕条件除外。其余情况下比较占用和预留的合计数量与 `p_banks`。

![预计算阈值比较](../figures/writeback/ready-threshold-flow.png)

图源：[ready-threshold-flow.drawio](../figures/writeback/ready-threshold-flow.drawio)。图示确定的二值输入；`i_partial=1` 且 `i_ready` 各位均为 1 时，有限位宽计数回绕，`o_full=0`。行 RAM 是独立组件，其读写接口见下表。

| 模块及源码 | 接口、功能与周期 |
|---|---|
| [`fifo_bank_watermark`](../../../rtl/npu/writeback/common/fifo_bank_watermark.sv) | 根据 `i_ready_banks`、`i_partial_write` 和 `i_reserve` 组合判断预留容量，或者在 `p_precomputed_threshold` 下使用 `i_ready_threshold`；输出 `o_full`。部分写入计入占用，有限位宽计数回绕按 RTL 表达式处理。 |
| [`fifo_ready_threshold`](../../../rtl/npu/writeback/common/fifo_ready_threshold.sv) | 组合比较 `i_ready` 与 `i_threshold`；大于阈值，或等于阈值且存在 `i_partial` 时置位 `o_full`，同时处理计数全一时的回绕。 |
| [`vec_s8_fifo_row_ram`](../../../rtl/npu/writeback/common/vec_s8_fifo_row_ram.sv) | `wr_en/wr_addr/wr_data` 在时钟边沿整行写入；`rd_en/rd_addr` 发起同步读取，`rd_data` 保持读取结果。`ASIC_SRAM` 选择 SRAM 包装，否则使用 `regfile`。S8 和 S16 缓存均实例化此模块，数据位宽由参数指定。 |

## 模块端口表

位宽保留 RTL 的参数表达式；`signed` 表示有符号元素，非打包数组维度列于元素位宽之后。

<!-- writeback-ports-begin -->

### `fifo_bank_watermark` 端口

| 端口 | 方向 | 位宽或范围 | 含义 |
|---|---|---|---|
| `i_reserve` | 输入 | `[31:0]` | 下一计算组需要预留的结果存储体数 |
| `i_ready_banks` | 输入 | `[p_count_width-1:0]` | 当前已完成写入的结果存储体数 |
| `i_partial_write` | 输入 | `1 位` | 当前另有一个未完成写入的结果存储体 |
| `i_ready_threshold` | 输入 | `[p_count_width-1:0]` | 预先计算的已完成存储体数量限制 |
| `o_full` | 输出 | `1 位` | 当前结果存储余量不足以满足预留需求 |

### `fifo_ready_threshold` 端口

| 端口 | 方向 | 位宽或范围 | 含义 |
|---|---|---|---|
| `i_ready` | 输入 | `[p_width-1:0]` | 当前已经完成写入的存储体数量 |
| `i_threshold` | 输入 | `[p_width-1:0]` | 当前分组允许的已完成存储体数量上限 |
| `i_partial` | 输入 | `1 位` | 当前还存在一个尚未完成写入的存储体 |
| `o_full` | 输出 | `1 位` | 加入当前部分写入后，存储体数量超过接收阈值 |

### `vec_s8_fifo_row_ram` 端口

| 端口 | 方向 | 位宽或范围 | 含义 |
|---|---|---|---|
| `clk` | 输入 | `1 位` | 工作时钟 |
| `wr_en` | 输入 | `1 位` | 使能当前结果行存储字写入 |
| `wr_addr` | 输入 | `[ADDR_WIDTH-1:0]` | 当前写入结果行的存储地址 |
| `wr_data` | 输入 | `[DATA_WIDTH-1:0]` | 当前写入的结果行数据字 |
| `rd_en` | 输入 | `1 位` | 使能结果行同步读取 |
| `rd_addr` | 输入 | `[ADDR_WIDTH-1:0]` | 当前读取结果行的存储地址 |
| `rd_data` | 输出 | `[DATA_WIDTH-1:0]` | 同步返回的结果行数据字 |
<!-- writeback-ports-end -->
