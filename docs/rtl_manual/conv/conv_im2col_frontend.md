# `conv_im2col_frontend` 模块参考手册

硬件图像转列（im2col）按卷积窗口将输入特征图实时组织为矩阵行列，隐式展开按需计算采样地址并读取输入样本，无需在片外存储器中保存完整的展开矩阵。下文中的 INT8 与 INT16 分别表示 8 位与 16 位有符号整数。

[卷积模块总览](../conv.md) · [前端流水与时序设计](../design/frontend-pipeline.md)

## 模块层次与子模块组成

`conv_im2col_frontend` 接收卷积配置与分块描述符，经由 2 项移位输入队列、Stage 0 无除法坐标步进器、双通路访存引擎与 Stage 2 流式对齐打包器，输出经过偏置校正的 16 位有符号矩阵样本。当前重构版本将原有的控制、几何计算与流式控制子模块合并至前端顶层，旧文件 `conv_im2col_control.sv`、`conv_im2col_geometry.sv`、`conv_im2col_stream.sv` 等保留为空白兼容桩。

前端顶层直接例化以下三个功能子模块：

| 实例名 | 模块名 | 源码路径 | 功能说明 |
|---|---|---|---|
| `u_divmod` | `conv_serial_divmod` | `rtl/npu/conv/im2col/conv_im2col_common_ops.sv` | 共享 Radix-4（每周期 2 位）串行无符号除模单元，仅在随机跳跃未命中连续性快照时恢复 `(oy, ox)` 与 `(ky, kx, ch)` |
| `u_cache` | `conv_im2col_cache` | `rtl/npu/conv/im2col/conv_im2col_cache.sv` | L1 组相联标签与数据缓存（支持 1 位 PLRU 替换、3 位分组标签比较与 2 项顺序预取），内部例化 `conv_axi_span_reader` 发起 AXI4 填充 |
| `u_fmt` | `conv_stream_formatter` | `rtl/npu/conv/im2col/conv_im2col_common_ops.sv` | Stage 2 纯组合对齐打包器，依据 `meta_head.byte_off` 提取样本并执行 INT8 9 位有符号偏置加法或 INT16 直通拼接 |

![conv_im2col_frontend 零气泡流水架构、本地 SRAM 快速通路与缓存分流结构](../../figures/im2col_frontend_arch_v2.png)

图源：[Draw.io 可编辑文件](../../figures/im2col_frontend_arch_v2.drawio)。

## 功能流水与工作阶段

### 配置接收与预计算

配置在 `cfg_valid && cfg_ready` 握手周期被接收，要求状态机处于 `ST_IDLE`、2 项输入队列为空、Stage 1 与元数据 FIFO 均为空且缓存处于空闲状态。前端随后进入 `ST_CFG1`，通过单个 3 级流水 `32×17` 共享乘法器在 14 步内依次计算张量字节数 `cache_cfg_bytes_q`、输出像素总数 `pos_count_q`、归约长度 `red_len_q`、行跨度 `row_bytes_q`、步长/膨胀字节跨度、换行回绕增量 `ox_wrap_bytes_q` / `kx_wrap_bytes_q` 与基准填充地址 `base_pad_addr_q`。

在 `ST_CFG4` 周期内，前端完成以下四项锁存：

1. 校验各维度非零、分组偏移不越界、INT8 偏置处于 `[-127, 128]`（或 INT16 偏置为 0 且 2 字节对齐）以及 33 位张量末地址不溢出。
2. 判断是否启用本地 SRAM 快速通路：当 `i_sp_fast_bytes != 0`、`input_base[31:16] == 16'hF000` 且整个输入张量完全落入片上本地 SRAM 范围时，将 `sp_fast_en_q` 置为 1。
3. 判断是否启用窄通道核宽打包：当输入为 INT8、`dilation_w == 1`、`1 < kernel_w <= 16` 且 `group_c == input_c == 1`（或 `3`）时，将 `pack_c1_en_q`（或 `pack_c3_en_q`）置为 1。
4. 向 `u_cache` 发出单拍 `cache_cfg_valid_q` 配置脉冲，清零缓存有效位并预计算 `end_m_1line_q` 与 `end_m_2line_q`。

### 分块入队与零气泡启动

分块描述符通过 `tile_valid && tile_ready` 进入 2 项移位寄存队列（`tq_head_q` / `tq_next_q`）。入队组合逻辑采用 8 位进位选择减法并行预计算分块有效列数 `active_cols`、合法性标志 `desc_ok_geom` 以及 `p_is_zero`、`q_is_tap0`、`q_is_tap1` 快速启动标志。

从队列弹出分块时，前端将 `tq_head_q.p0` 与 `saved_p0`、`saved_pn`、`p_is_zero` 并行比对，将 `tq_head_q.q0` 与 `saved_q0`、`saved_qn`、`saved_qt1`、`saved_qt2`、`saved_qf`、`saved_qrow`、`q_is_tap0`、`q_is_tap1` 并行比对。当 `hit_p_any && hit_q_any` 同时成立时：

- 在 `ST_IDLE` 状态下，前端直接装入坐标寄存器并跳转至 `ST_STREAM`，无需除法器与乘法器介入。
- 在 `ST_STREAM` 发射当前分块最后一拍时，前端拉高 `tq_pop_b2b`，在同一上升沿弹出下一分块并完成坐标重装，实现连续分块间的零气泡衔接。
- 当 `p0` 或 `q0` 未命中任何快照时，前端按需依次执行 `ST_DIV_P`、`ST_DIV_Q1`、`ST_DIV_Q2` 串行除模与 `ST_INIT_A` 共享乘法初始化，完成后转入 `ST_STREAM`。

### 采样位置有效判别与数据来源

Stage 0 在流式推进过程中同时维护输入采样坐标 `(cur_in_y_q, cur_in_x_q)` 与剩余边界 `(cur_y_rem_m1_q, cur_x_rem_m1_q)`，采样有效条件等价于：

```text
0 <= cur_in_y_q < input_h   <=>   !cur_in_y_q[17] && !cur_y_rem_m1_q[18]
0 <= cur_in_x_q < input_w   <=>   !cur_in_x_q[17] && !cur_x_rem_m1_q[18]
cur_cols_rem_act_q > 0      <=>   !s0_past_active
```

| 判定信号 | 判断条件与作用对象 | 对访存与输出的控制效果 |
|---|---|---|
| `tile_desc_ok` | `cfg_valid_q && !error_q` 且 `tile_rows` 非零不超过 `SIZE`、`tile_cols <= SIZE`、`tile_q0 < red_len_q`、`tile_p0 + tile_rows <= pos_count_q` | 决定分块是否合法启动；不合法时拉高 `tile_error` 与累计 `error` |
| `s0_is_pad` | `s0_past_active \|\| s0_oob_coord`（坐标负值、超出输入高宽或超出归约长度） | 置高时不发起 SRAM 或缓存读请求，仅向 `meta_fifo_q` 推入补零元数据，Stage 2 输出 `16'sd0` |
| `s0_beat_mask` | 依据剩余列数、总线字内剩余字节 `m_cap_k`、通道剩余量或 `C=1/C=3` 核宽打包约束生成的温度计掩码 | 控制本拍有效输出通道及 Stage 0 列步进宽度 `s0_step_cols` |
| `wr_valid` | `!meta_empty && !stream_err_q && (meta_head.is_pad \|\| data_rsp_valid) && !out_err_seen` | 与 `wr_ready` 握手完成本拍交付；末拍握手后拉高单周期 `tile_done` |

### 双通路访存与 L1 缓存机制

非补零节拍依据 `sp_fast_en_q` 选择两条独立访存路径之一：

1. **0xF000_0000 本地 SRAM 快速通路（`sp_fast_en_q = 1`）**：Stage 0 直接通过 `o_sp_fast_rd_en` 与 `o_sp_fast_rd_addr` 读取片上 128 位本地 SRAM（仅在 `i_sp_fast_rd_gnt = 1` 时推进），同时将元数据直接推入 8 项 `meta_fifo_q`。返回数据在 `R1` 级按 `sp_r1_lane_q` 选出 64 位或 32 位总线字，经 `sp_rsp_fifo_q`（空队列时直接旁路）送入 `u_fmt`。
2. **外部存储器 L1 缓存通路（`sp_fast_en_q = 0`）**：Stage 0 先将地址与元数据寄存至 Stage 1（`s1_*_q`），再由 Stage 1 同步向 `u_cache` 发射对齐地址 `cache_req_addr` 并向 `meta_fifo_q` 推入元数据。`u_cache` 内部采用 2 路组相联结构与 1 位 PLRU 替换，命中时单拍返回，未命中时经 `conv_axi_span_reader` 发起裁剪后的 AXI4 突发读取并在末拍经 `fill_retire_direct` 直接交付。

![conv_im2col_cache L1 组相联标签与数据缓存微架构及替换机制](../../figures/im2col_cache_l1_pipeline.png)

图源：[Draw.io 可编辑文件](../../figures/im2col_cache_l1_pipeline.drawio)。

在 `axi_dual_block_dma` 中，`u_cache` 的 AXI4 读端口直接接入共享读仲裁器，线性 DMA 读端口（权重、偏置、量化参数）则经由 `conv_axi_read_guard` 执行 4 区间越界保护、4 KiB 页边界检查与 `s_bypass_guard` 旁路控制，从而避免对图像转列通道重复施加守卫延迟。

### 时序与寄存器资源特征

前端通过 `timing_v5` 进位选择拆分（5 位/27 位 `q` 偏移拆分、`3+7+8` 与 `3+8+8` 初始坐标拆分、温度计码查表求高位进位/借位）将全部寄存器到寄存器路径压缩至 12 级逻辑以内，输入到寄存器路径不超过 11 级，寄存器到输出路径不超过 8 级。同时，时序逻辑将异步复位严格收敛至 65 个控制状态、有效位、指针与计数器寄存器，相较重构前的 3,137 个 FDCE 触发器减少了 98.5%，降低时钟树与复位网络布线压力。

## 卷积窗口示例与 C=3 核宽打包推导

### 基础滑窗与样本复用示例

下例采用 `3×3×2` INT8 输入、`2×2` 卷积核、步长 1、膨胀 1、上左填充 1 与 `2×2` 输出，展示输入像素在展开矩阵中的复用关系及点积累加结果。

![输入样本、滑窗填充与展开矩阵复用](../figures/conv/im2col-data-reuse.png)

图源：[Draw.io](../figures/conv/im2col-data-reuse.drawio) · [SVG](../figures/conv/im2col-data-reuse.svg)。

![卷积窗口与权重逐项乘加示例](../figures/conv/conv-dot-product-example.png)

图源：[Draw.io](../figures/conv/conv-dot-product-example.drawio) · [SVG](../figures/conv/conv-dot-product-example.svg)。

### C=3 3×3 卷积核宽打包与本地 SRAM 直通数值示例

设输入张量为 `5×5×3` INT8，卷积核 `3×3`，步长 1，膨胀 1，上左填充 1，`input_base = 0xF000_0000`，`i_sp_fast_bytes = 65536`，前端配置为 `BUS_WIDTH = 64`、`LANES = 8`。输出点 `p = 6`（`oy = 1, ox = 1`）的 `tile_cols = 16` 分块在启用 `pack_c3_en_q = 1` 与 `sp_fast_en_q = 1` 后，Stage 0 在 4 拍内完成全部 16 列数据的本地 SRAM 直通发射：

- **Beat 0（`q = 0..7`）**：读取 SRAM 字 `16'h0000` 低 64 位（字节 `0x00..0x07`），单拍合并 `(ky=0, kx=0)` 全部 3 通道、`(ky=0, kx=1)` 全部 3 通道与 `(ky=0, kx=2)` 的前 2 通道，共 8 通道（`mask_val_k = 8'hFF`，`pack_dkx_k = 2`）。
- **Beat 1（`q = 8`）**：读取 SRAM 字 `16'h0000` 高 64 位首字节 `0x08`（`ky=0, kx=2, ch=2`），`mask_val_k = 8'h01`，触发 `pack_ky_wrap = 1` 并经 3:2 进位保留加法器跳过窗口外 6 字节定位至 `0x0F`（`ky=1, kx=0, ch=0`）。
- **Beat 2（`q = 9`）**：读取 SRAM 字 `16'h0000` 末字节 `0x0F`，因字内偏移 `s0_byte_off = 7` 受 64 位字边界截断，单拍输出 1 通道，推进至 `0x10`。
- **Beat 3（`q = 10..15`）**：读取 SRAM 字 `16'h0001` 低 64 位（字节 `0x10..0x15`），受分块剩余 6 列截断输出 `mask_val_k = 8'h3F`，覆盖 `(ky=1, kx=0)` 后 2 通道、`(ky=1, kx=1)` 全部 3 通道与 `(ky=1, kx=2)` 首通道，同时将 `q = 16` 存入 `saved_qn` 供下一分块零气泡衔接。

![C=3、3×3 卷积核的核宽（kx）打包与 0xF000_0000 本地 SRAM 直通访存数值推导](../../figures/im2col_c3_kx_packing_walkthrough.png)

图源：[Draw.io 可编辑文件](../../figures/im2col_c3_kx_packing_walkthrough.drawio)。

## 逐信号接口列表

来源：`rtl/npu/conv/im2col/conv_im2col_frontend.sv`。

| 信号 | 方向 | 位宽或维度 | 作用 |
|---|---|---|---|
| `clk` | 输入 | `1` | 前端、除模单元、缓存与本地 SRAM 直通接口的工作时钟 |
| `rst_n` | 输入 | `1` | 低有效异步复位（仅连接 65 个控制状态、有效位、指针与计数器寄存器） |
| `cfg_valid` | 输入 | `1` | 卷积配置有效 |
| `cfg_ready` | 输出 | `1` | 前端处于完全空闲且能够接收新卷积配置 |
| `cfg` | 输入 | `$bits(conv_im2col_pkg::conv_cfg_t)` | 卷积张量尺寸、分组、核参数、偏移、数据类型与缓存控制配置 |
| `cfg_sched_r` | 输入 | `[31:0]` | 兼容外部调度提示端口（当前版本保留接口兼容性，不参与内部计算） |
| `cfg_sched_groups` | 输入 | `[31:0]` | 兼容外部调度提示端口（当前版本保留接口兼容性，不参与内部计算） |
| `coord_hint_valid`、`coord_hint_id`、`coord_hint_config`、`coord_hint_p0`、`coord_hint_q0` | 输入 | `1` / `16` / `16` / `32` / `32` | 兼容外部坐标提示输入端口 |
| `coord_hint_ready`、`coord_hint_ready_early` | 输出 | `1` / `1` | 兼容外部坐标提示就绪输出（恒为 `1'b1`） |
| `coord_final_valid`、`coord_final_id`、`coord_final_config`、`coord_final_fields`、`coord_final_ready` | 输入 / 输出 | `1` / `16` / `16` / `192` / `1` | 兼容外部最终坐标通道（`coord_final_ready` 恒为 `1'b1`） |
| `coord_cancel_valid`、`coord_cancel_id`、`coord_cancel_config`、`coord_cancel_all` | 输入 | `1` / `16` / `16` / `1` | 兼容外部坐标取消端口 |
| `tile_valid` | 输入 | `1` | 输入分块描述符有效 |
| `tile_ready` | 输出 | `1` | 2 项移位分块队列未满且配置有效无错误（纯寄存输出） |
| `tile_p0` | 输入 | `[31:0]` | 分块首个输出空间位置索引 |
| `tile_q0` | 输入 | `[31:0]` | 分块首个归约窗口位置索引 |
| `tile_rows` | 输入 | `[RW-1:0]` | 分块包含的输出行数 |
| `tile_cols` | 输入 | `[RW-1:0]` | 分块列数，零值表示完整的 `SIZE` 列 |
| `tile_slot` | 输入 | `[SLOT_W-1:0]` | 分块写入的目标存储槽索引 |
| `tile_narrow` | 输入 | `1` | 启用窄通道输出格式（受 `NARROW_LANES` 限制） |
| `tile_group` | 输入 | `[31:0]` | 分块所属通道组索引（兼容接口） |
| `wr_valid` | 输出 | `1` | Stage 2 当前校正样本输出有效 |
| `wr_ready` | 输入 | `1` | 下游存储能够接收当前输出节拍 |
| `wr_slot` | 输出 | `[SLOT_W-1:0]` | 当前输出节拍的目标存储槽 |
| `wr_row` | 输出 | `[CW-1:0]` | 当前输出节拍的分块行索引 |
| `wr_col` | 输出 | `[CW-1:0]` | 当前输出节拍的首列索引 |
| `wr_data` | 输出 | `signed [15:0] [LANES]` | 各输出通道经偏置校正与符号扩展后的 16 位有符号样本 |
| `wr_mask` | 输出 | `[LANES-1:0]` | 各输出通道的有效掩码位 |
| `wr_last` | 输出 | `1` | 当前输出节拍为所属分块的最后一拍 |
| `tile_done` | 输出 | `1` | 分块最后一拍完成握手后的单周期完成脉冲 |
| `tile_error` | 输出 | `1` | 分块描述符非法或 AXI4 读取返回错误时的单周期错误脉冲 |
| `error` | 输出 | `1` | 配置或运行期间锁存的累计错误标志 |
| `busy` | 输出 | `1` | 前端非空闲标志（等价于 `!cfg_ready`） |
| `arvalid`、`arready`、`araddr`、`arlen`、`arsize`、`arburst` | 输出 / 输入 | `1` / `1` / `32` / `8` / `3` / `2` | `u_cache` 内部 `conv_axi_span_reader` 驱动的 AXI4 读地址通道 |
| `rvalid`、`rready`、`rdata`、`rresp`、`rlast` | 输入 / 输出 | `1` / `1` / `BUS_WIDTH` / `2` / `1` | `u_cache` 内部 `conv_axi_span_reader` 接收的 AXI4 读数据通道 |
| `i_sp_fast_bytes` | 输入 | `[31:0]` | 片上共享本地 SRAM 当前可供直通访问的有效字节容量（默认 `32'd0`） |
| `o_sp_fast_rd_en` | 输出 | `1` | 本地 SRAM 128 位直通读使能（由 Stage 0 直接驱动） |
| `o_sp_fast_rd_addr` | 输出 | `[15:0]` | 本地 SRAM 128 位字地址（`{4'd0, sp_s0_addr16[15:4]}`） |
| `i_sp_fast_rd_gnt` | 输入 | `1` | 顶层仲裁授予本地 SRAM 直通读权限（在 `npu_top` 中等于 `!i_sp_rd_en`） |
| `i_sp_fast_rd_data` | 输入 | `[127:0]` | 本地 SRAM 同步返回的 128 位读数据 |
