# 写回控制

![写回控制状态转换](../figures/writeback/writer-flow.png)

图源：[writer-flow.drawio](../figures/writeback/writer-flow.drawio) · [SVG](../figures/writeback/writer-flow.svg)。

### `oa_writer`

源码：[oa_writer.sv](../../../rtl/npu/writeback/writer/oa_writer.sv)。

`init_cfg` 采样写回配置。`oa_fifo_req` 或 `output_valid` 触发请求准备；`output_valid && output_ready` 接收 `output_data` 和 `output_mask`。`switch_row` 为输入接口，源码中的拍和行计数由已接收拍数及配置计算。

`write_oa_req` 在 `S_REQ` 和 `S_START` 保持有效；`S_REQ` 收到 `write_oa_granted` 后进入 `S_START`，`dma_start = (state == S_START) && write_oa_granted`。`dma_src_wvalid = (state == S_WRITE) && output_valid`，`output_ready = (state == S_WRITE) && dma_src_wready`；数据和掩码直接传递。`write_done` 是 `S_WRITE` 中 `dma_done` 的上升沿事件；最后一个块或合并组完成时，`oa_calc_over` 寄存为一个周期，状态进入 `S_DONE` 并等待新配置。

`coalesce_group_start` 在满足 `dma_start && cfg_coalesce && !cfg_is_mode` 时有效，`coalesce_row_tiles` 提供组内行块数。各信号的方向、范围和作用列于本章模块端口表。

状态顺序为 `S_IDLE → S_REQ → S_START → S_WRITE`。DMA 完成后更新地址和分块，尚有数据时返回 `S_IDLE`；`k` 或 `m` 为零时 `cfg_has_tiles` 为零，模块不发出写回请求。

### 写回握手与背压示例

以下两幅图取自同一完整时序图，分别展示时刻 0 至 6 和 5 至 10。

![写回请求与启动](../figures/writeback/writer-backpressure-early.png)

![写回背压与完成](../figures/writeback/writer-backpressure-late.png)

图示最后一个写回块，授予信号在 `S_REQ` 与 `S_START` 期间保持有效。写数据 `D0` 在 DMA 未就绪时保持稳定，刻度 7 的上升沿接收 `D0`，刻度 8 的上升沿接收 `D1`；随后 `dma_done` 产生，刻度 9 的上升沿更新完成状态。数据与授予持续时间是此示例的输入条件。[完整时序图](../figures/writeback/writer-backpressure.png) · [WaveJSON 源文件](../figures/writeback/writer-backpressure.json5) · [SVG](../figures/writeback/writer-backpressure.svg) · [离线交互页面](../figures/writeback/writer-backpressure.html)。

[`oa_writer_compare`](../../../rtl/npu/writeback/writer/oa_writer_compare.sv) 为组合比较器：输入 `i_value`、排他上界 `i_limit`，输出 `o_less`，用于块坐标及合并列范围判断。

## 模块端口表

位宽保留 RTL 的参数表达式；`signed` 表示有符号元素，非打包数组维度列于元素位宽之后。

<!-- writeback-ports-begin -->

### `oa_writer` 端口

| 端口 | 方向 | 位宽或范围 | 含义 |
|---|---|---|---|
| `clk` | 输入 | `1 位` | 工作时钟 |
| `rst_n` | 输入 | `1 位` | 低有效复位 |
| `init_cfg` | 输入 | `1 位` | 接收任务参数并初始化当前模块 |
| `write_oa_req` | 输出 | `1 位` | 请求共享 DMA 执行输出结果写回 |
| `write_oa_granted` | 输入 | `1 位` | 输出写回请求已获得共享 DMA 授予 |
| `dst_base` | 输入 | `[REG_WIDTH-1:0]` | 输出矩阵的首字节地址 |
| `dst_row_stride_b` | 输入 | `[REG_WIDTH-1:0]` | 输出矩阵相邻行的字节步长 |
| `k` | 输入 | `[REG_WIDTH-1:0]` | 输出矩阵行数 |
| `m` | 输入 | `[REG_WIDTH-1:0]` | 输出矩阵列数 |
| `ia_reuse_num` | 输入 | `[REG_WIDTH-1:0]` | 一组输入缓存的复用矩阵块数 |
| `is_mode` | 输入 | `1 位` | 选择输入驻留数据流 |
| `output_16bits` | 输入 | `1 位` | 写回结果采用 16 位有符号格式 |
| `coalesce_enable` | 输入 | `1 位` | 启用相邻矩阵块的连续行合并写回 |
| `coalesce_cols` | 输入 | `[4:0]` | 当前合并分组包含的列矩阵块数 |
| `coalesce_group_start` | 输出 | `1 位` | 启动当前矩阵块分组的合并读取 |
| `coalesce_row_tiles` | 输出 | `[4:0]` | 当前合并分组包含的行矩阵块数 |
| `oa_fifo_req` | 输入 | `1 位` | 已有完整结果块可供写回 |
| `vec_valid_num_col` | 输出 | `[$clog2(VLEN)-1:0]` | 当前矩阵块最后一个有效列的编号 |
| `vec_valid_num_row` | 输出 | `[$clog2(VLEN)-1:0]` | 当前矩阵块最后一个有效行的编号 |
| `output_valid` | 输入 | `1 位` | 当前输出数据拍有效 |
| `switch_row` | 输入 | `1 位` | 结果 FIFO 的当前数据拍结束一行 |
| `output_ready` | 输出 | `1 位` | 下游可接收当前输出数据拍 |
| `output_mask` | 输入 | `[BUS_WIDTH/8-1:0]` | 当前输出拍的有效字节掩码 |
| `output_data` | 输入 | `[BUS_WIDTH-1:0]` | 当前输出拍的总线数据 |
| `dma_start` | 输出 | `1 位` | DMA 接口：启动本次块传输 |
| `dma_is_write` | 输出 | `1 位` | DMA 块传输方向，恒为 1，表示写入 |
| `dma_linear_read_mode` | 输出 | `1 位` | DMA 读取模式字段，恒为 0 |
| `dma_base_addr` | 输出 | `[REG_WIDTH-1:0]` | 本次输出写回的首字节地址 |
| `dma_row_stride` | 输出 | `[REG_WIDTH-1:0]` | DMA 接口：相邻传输行的字节步长 |
| `dma_rows_to_read` | 输出 | `[REG_WIDTH-1:0]` | 本次输出写回命令的行数 |
| `dma_burst_len_m1` | 输出 | `[7:0]` | DMA 接口：每行突发传输拍数减一 |
| `dma_slot_id` | 输出 | `1 位` | DMA 读取目标槽号字段，恒为 0 |
| `dma_use_16bits` | 输出 | `1 位` | 写回 DMA 接口的元素精度选择 |
| `dma_lhs_zp` | 输出 | `signed [REG_WIDTH-1:0]` | DMA 通用接口的零点字段，恒为 0 |
| `dma_src_wdata` | 输出 | `[BUS_WIDTH-1:0]` | DMA 接口：发送到写引擎的总线数据 |
| `dma_src_wmask` | 输出 | `[BUS_WIDTH/8-1:0]` | DMA 接口：发送到写引擎的逐字节使能 |
| `dma_src_wvalid` | 输出 | `1 位` | DMA 接口：待发送写数据有效 |
| `dma_src_wready` | 输入 | `1 位` | DMA 接口：写引擎可接收当前数据拍 |
| `dma_busy` | 输入 | `1 位` | DMA 接口：块传输正在执行 |
| `dma_done` | 输入 | `1 位` | DMA 接口：本次块传输完成 |
| `write_done` | 输出 | `1 位` | 当前输出写回命令已经完成 |
| `oa_calc_over` | 输出 | `1 位` | 当前任务的全部输出结果已经写回 |

### `oa_writer_compare` 端口

| 端口 | 方向 | 位宽或范围 | 含义 |
|---|---|---|---|
| `i_value` | 输入 | `[p_width-1:0]` | 待检查的索引或字节偏移 |
| `i_limit` | 输入 | `[p_width-1:0]` | 当前范围的排他上界 |
| `o_less` | 输出 | `1 位` | 输入值严格小于上界 |
<!-- writeback-ports-end -->
