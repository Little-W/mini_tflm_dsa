# block_dma 矩阵、Im2Col 与 Window Cache 架构规范

## 1. 模块职责与默认配置

共享 `block_dma` 接收矩阵分块描述符与向量窗口描述符。普通 GEMM 描述符读取外部矩阵或片上 Scratchpad；Conv 描述符根据原始 NHWC 图像实时生成隐式输入矩阵。`ia_loader` 和 `kernel_loader` 提交矩阵坐标并接收元素流，图像几何、原始数据缓存、读写保护及 AXI4 访问由 DMA 与片上地址路由层共同管理。

WS Conv 由 `ia_loader` 请求 im2col，IS Conv 由 `kernel_loader` 请求 im2col。深度卷积（DW）与空间池化通过带标签的窗口接口共用同一前端与窗口缓存。写回融合模块 `npu_fusion_add` 在非向量任务期间复用仲裁器的 `C_DW` 线性读通道预取残差张量，并与 `0xF000_0000` 片上地址窗协作。

| 模块 | 源码路径 | 职责 |
|---|---|---|
| `axi_block_dma_arbiter` | `rtl/npu/dma/block/axi_block_dma_arbiter.sv` | 客户端仲裁、描述符寄存、返回标签、在途计数、`C_DW` 保护旁路标记与错误排空 |
| `axi_dual_block_dma` | `rtl/npu/dma/block/axi_dual_block_dma.sv` | 线性与 im2col 描述符执行、前端配置、读地址与写数据缓冲、读写保护与 AXI 读复用 |
| `axi_linear_block_dma` / `axi_write_page_guard` | `rtl/npu/dma/block/axi_linear_block_dma.sv` | 线性读写、多在途请求、行合并、4 KiB 边界分段、保护旁路随路传递与写回 |
| `conv_axi_read_guard` | `rtl/npu/conv/axi_read/conv_axi_read_guard.sv` | 卷积四区间有效字节保护、尾部补零、4 KiB 边界拆分与 `s_bypass_guard` 旁路放行 |
| `conv_axi_read_mux` | `rtl/npu/conv/axi_read/conv_axi_read_datapath.sv` | 线性读保护通道与图像前端缓存通道的按突发 AXI 读复用 |
| `conv_im2col_frontend` | `rtl/npu/conv/im2col/conv_im2col_frontend.sv` | 三级解耦流水坐标步进、连续性缓存、边界判断、padding、元数据队列与流式对齐输出（整合原几何、描述符与流式子模块） |
| `conv_serial_divmod` / `conv_stream_formatter` | `rtl/npu/conv/im2col/conv_im2col_common_ops.sv` | 共享 Radix-4（2-bit/cycle）串行除模器与 Stage 2 流式字节提取及有符号零点校正器 |
| `conv_windowed_cache` | `rtl/npu/dma/cache/conv_windowed_cache.sv` | 原始图像两路组相联窗口缓存、单周期清零元数据、1-bit PLRU 替换、两项顺序预取与需求晋升（整合原元数据、预取与请求路径子模块） |
| `conv_sdp_ram` | `rtl/npu/dma/cache/conv_sdp_ram.sv` | 具有独立读写宽度的多 bank 同步缓存数据存储 |
| `conv_window_queue` / `s16_window_coalesce` | `rtl/npu/dma/window/conv_window_queue.sv` | VCE 窗口描述符预取队列、目标标签保序维护与 S16 跨字旋转合并器 |
| `npu_local_sram_router` | `rtl/axi_top/npu_local_sram_router.sv` | `0xF000_0000` 片上地址窗拦截、64 位与 128 位协议桥接及外部 AXI 直通 |
| `ia_loader` / `kernel_loader` | `rtl/npu/loaders/` | 按有效元素掩码接收矩阵行并管理计算缓冲 |
| `npu_top` / `npu_axil_top` | `rtl/npu/top/npu_top.sv`、`rtl/axi_top/npu_axil_top.sv` | 任务配置、WS/IS 角色、`C_DW` 读通道复用、片上地址路由集成与整项任务完成控制 |

`SIZE=16` 的顶层参数默认配置 `IM2COL_CACHE_BYTES=8192`、`CONV_CACHE_WAYS=2`、`CONV_LINE_BYTES=128`，即 `32 sets × 2 ways × 128 B = 8 KiB` 的图像缓存，缓存组数按容量、路数和行长计算。顶层默认 `VECTOR_PE_COUNT=min(SIZE, 16)`，`WINDOW_LANES` 在 `VECTOR_PE_COUNT >= 16` 时取 16，否则取 `BUS_WIDTH/8`。构建默认值与统一共享存储分配见 [硬件架构](architecture.md)，指定比较配置见 [DW 共享量化与性能比较](dw_shared_quant_20261121.md)。

## 2. 双路块 DMA 读写数据路径

![双路块 DMA 与 AXI 读保护微架构数据流](figures/dma_im2col_read_guard_detail.png)

```mermaid
flowchart TD
    L["IA / kernel / bias / quant / C_DW / VCE 窗口请求"] --> A["axi_block_dma_arbiter：仲裁、寄存描述符与 C_DW 旁路标记"]
    A --> D["axi_dual_block_dma：线性与图像统一调度"]
    D --> R["axi_linear_block_dma + 读地址寄存缓冲"]
    R --> G["conv_axi_read_guard：四区间保护、4 KiB 拆分与 bypass_guard"]
    D --> F["conv_im2col_frontend + conv_windowed_cache"]
    G --> M["conv_axi_read_mux：读通道突发复用"]
    F --> M
    D --> W["写数据寄存缓冲 + axi_write_page_guard"]
    M --> S["npu_local_sram_router：0xF000_0000 地址窗拦截"]
    W --> S
    S --> SP["npu_top 统一 128 位片上 Scratchpad 端口"]
    S --> E["外部 AXI4 互连与内存"]
    R --> O["带标签的矩阵元素流与原始数据流"]
    F --> O
    O --> L
```

任务开始时提交完整图像几何，每个分块提交矩阵坐标。缓存内容在同一任务的窗口、tile 和加载器请求之间保留。写命令经过写数据寄存缓冲 `u_write_data_buffer` 与 4 KiB 写页保护器 `axi_write_page_guard` 独立运行，可以与线性读取或窗口读取重叠。

## 3. 数学矩阵映射与 WS/IS 角色

对当前 batch 和输入通道组，定义：

$$
P=H_oW_o,\qquad Q=K_hK_wC_g,\qquad O=C_{out}/groups.
$$

隐式输入矩阵为 `A[P,Q]`，OHWI 权重视为 `B[O,Q]`，输出为 `C[P,O]`。`O` 表示当前硬件任务的输出通道数。公共寄存器使用 `k=P, n=Q, m=O`；`lhs_base` 为原始 NHWC 输入地址，`rhs_base` 为 OHWI 权重地址。分组调用由驱动逐组提交，输出行距可以保留完整层的通道数。

对于元素 `(p,q)`，前端按以下坐标读取 S8 输入：

```text
oy = p / output_w
ox = p % output_w
tap = q / group_c
channel_in_group = q % group_c
ky = tap / kernel_w
kx = tap % kernel_w
iy = oy * stride_h - pad_top  + ky * dilation_h
ix = ox * stride_w - pad_left + kx * dilation_w
addr = input_base + (iy * input_w + ix) * input_c
       + group_offset + channel_in_group
```

合法图像坐标返回 `sign_extend_s8(input[addr]) + input_offset`。padding 和 `q >= Q` 的归约尾部直接返回校正后的零值，并保持相应输出元素有效；这些位置不发出原图请求。offset 在前端处理一次。

| 模式 | IA loader 接收 | Kernel loader 接收 | 计算方向 |
|---|---|---|---|
| GEMM WS/IS | 外部矩阵或片上 Scratchpad 矩阵 | 外部矩阵或片上 Scratchpad 矩阵 | 普通矩阵模式 |
| Conv WS | `A[p,q]` 的 im2col 块 | `B[o,q]` 权重块 | `A × Bᵀ` |
| Conv IS | `B[o,q]` 权重块 | `A[p,q]` 的 im2col 块 | 内部计算 `B × Aᵀ`，由输出转置得到 `C[p,o]` |

DMA 返回的局部行始终表示输出空间位置 `p`，局部列表示展开归约坐标 `q`。IS 的 kernel buffer 和输出缓冲负责对应的装载与转置，bias 和逐通道量化仍沿最终输出通道索引。

## 4. Im2Col 微架构数据流详解

[`conv_im2col_frontend.sv`](../rtl/npu/conv/im2col/conv_im2col_frontend.sv) 采用**输入队列 + 连续性缓存 + 三级解耦流水**微架构，将几何预计算、地址步进、缓存访存与数据格式对齐拆分至独立流水段，缓存命中时维持 1 beat/cycle 的连续吞吐。

![Im2Col 微架构数据流与 Conv2D 及 ConvDW 逐步实例](figures/im2col_dataflow_and_examples.png)

![Im2Col 标准 Conv2D 与 Depthwise Conv2D 寻址方格逐步推演](figures/im2col_conv2d_grid_walkthrough.png)

### 4.1 配置预计算、两项输入队列与连续性缓存

1. **单乘法器配置预计算（`ST_CFG1` / `ST_CFG4`）**：任务配置握手（`cfg_valid && cfg_ready`）后，前端复用单个 3 级流水 32×17 位无符号乘法器（`sh_mul_a_q * sh_mul_b_q -> sh_mul_p_q`），在 14 个配置步骤中一次性计算 `red_len_q`（$Q$）、`pos_count_q`（$P$）、`row_bytes_q`、`stride_x_bytes_q`、`stride_y_bytes_q`、`dil_x_bytes_q`、`dil_y_bytes_q`、`ox_wrap_bytes_q`（行尾换行字节差值）、`kx_wrap_bytes_q`（卷积核换行字节差值）与 `base_pad_addr_q`（`input_base + group_off_bytes - pad_top * row_bytes - pad_left * elem_c_bytes`）。随后在 `ST_CFG4` 校验 32 位地址上界并向 `conv_windowed_cache` 发送单拍配置脉冲 `cache_cfg_valid_q`。在随后的整个 `ST_STREAM` 阶段不再使用任何乘法器。
2. **2 项移位寄存 Tile 输入队列（`tq_head_q` / `tq_next_q`）**：`tile_ready` 由 `!tq_full && !cache_cfg_valid_q && cfg_valid_q && !error_q` 纯寄存器驱动，彻底切断下游状态机与缓存反压至 `axi_dual_block_dma` 的组合路径，使相邻描述符可实现零气泡衔接。
3. **多级连续性缓存与 Radix-4 除模回退**：描述符出队时，硬件优先比对多组历史坐标快照，实现零周期坐标恢复：
   - **空间轴 $p$ 快照**：`saved_p0`（当前 tile 起点）、`saved_pn`（上一 tile 末行推进后的下一顺序起点）以及 `p0 == 0` 常量直达（`hit_p_zero`）；
   - **标准 Conv2D 归约轴 $q$ 快照**：`saved_q0`（当前 tile 起点）、`saved_qn`（首行末尾自动捕获的下一顺序 $q$ 起点）以及 `q0 < group_c` 首 tap 直达（`hit_q_tap0`）；
   - **DW / 空间池化跨 tap 专属快照**：`ST_STREAM` 启动后后台两拍状态机 `qt_step_q` 自动预计算 `+1 * group_c`（`saved_qt1`）与 `+2 * group_c`（`saved_qt2`）的 `(ky, kx, dy, dx, off)`，同时在进入新输出像素时（`t_new_p_q = 1`）捕获首个 tap 快照 `saved_qf`。对于仅 1 拍即退出 `ST_STREAM` 的单拍 DW 窗口，若下一请求跳过 padding tap 直接访问 `+2 * group_c` 而后台尚在生成 `saved_qt2`，状态机进入 `ST_QT2_CHECK` 仅等待 1 拍即命中；
   - **随机跳转回退**：仅当 $p$ 或 $q$ 均未命中上述快照时，才调用 [`conv_im2col_common_ops.sv`](../rtl/npu/conv/im2col/conv_im2col_common_ops.sv) 中的共享 Radix-4（2-bit/cycle）串行除模器 `conv_serial_divmod`（`ST_DIV_P` / `ST_DIV_Q1` / `ST_DIV_Q2`，预寄存 `3 * divisor` 单级并行比较 `{1x, 2x, 3x}`，最多 16 拍完成，且对 `dividend < divisor` 或 `divisor == 1` 提供 1 拍快路径），再经 `ST_INIT_A` 复用共享乘法器恢复起始地址偏移。

### 4.2 三级解耦执行流水

- **Stage 0（无乘法器坐标步进与温度计掩码步长计算）**：在 `ST_STREAM` 状态中维护当前 `(cur_oy_q, cur_ox_q, cur_ky_q, cur_kx_q, cur_ch_rem_q)` 以及剩余合法边界 `cur_iy_rem_q = input_h - cur_iy_q`、`cur_ix_rem_q = input_w - cur_ix_q` 与基址 `cur_p_addr_q`、`cur_q_off_q`。padding 判定仅需检查 `cur_iy + cur_dy` 与 `cur_ix + cur_dx` 的符号位及剩余边界差值，无需额外加法比较器链。单拍有效列步长 `s0_step_cols` 通过并行温度计掩码（`mask_tile`、`mask_act`、`mask_ch`、`mask_max` 与跨字对齐上限 `mask_cap`）取按位与生成 `s0_beat_mask`，自动处理通道尾部、卷积核位置边界、窄输出限制与缓存字边界切分；地址步进全部采用预计算差值累加（`cur_p_addr_q + stride_x_bytes_q / ox_wrap_bytes_q`、`cur_q_off_q + dil_x_bytes_q / kx_wrap_bytes_q`）。
- **Stage 1（请求寄存与 8 项元数据 FIFO）**：Stage 0 推进时将 `(slot, row, col, mask, is_pad, last, byte_addr, byte_off)` 寄存至 `s1_*_q`。在 `s1_can_issue` 成立时，一方面将元数据压入 8 项循环队列 `meta_fifo_q`（`META_DEPTH = 8`），另一方面仅在 `!s1_is_pad_q` 时向 `conv_windowed_cache` 发出字对齐读请求 `cache_req_addr`；padding 拍与归约尾部越界拍不占用缓存带宽。
- **Stage 2（`conv_stream_formatter` 流式对齐与零点校正）**：队首 `meta_head` 若标记 `is_pad = 1` 则无需等待缓存响应，在下游 `wr_ready` 有效时零延迟直出校正零值；若 `is_pad = 0` 则与 `cache_rsp_valid` 同步出队，由纯组合模块 `conv_stream_formatter` 按 `byte_off` 从 `BUS_WIDTH`（128 位缓存读字）中提取各通道字节，对 S8 元素执行 `sign_extend_s8(s8_val) + input_offset[8:0]` 的 9 位有符号加法并符号扩展至 16 位（S16 模式直接拼接相邻高低字节），无效掩码通道置零。末拍（`meta_head.last = 1`）出队时同步发布单拍完成脉冲 `tile_done_q`，无额外排空状态气泡。

## 5. 标准 3×3 Conv2D 与 3×3 Depthwise Conv2D 逐步实例推演

以下采用具体小尺寸张量，完整推演标准 3×3 Conv2D 与 3×3 Depthwise Conv2D 在硬件中的坐标变换、padding 短路、描述符生成、通道分组与下游喂送流程。

### 5.1 实例一：标准 3×3 Conv2D（WS 矩阵数据流）

**配置参数**：输入张量 `H=4, W=4, C_in=8`（NHWC，S8，`input_base = 0x1000`，`input_offset = +128`），权重 `C_out=16, Kh=3, Kw=3`（`stride=1, pad=1, dilation=1`），单通道组 `group_offset=0, group_c=8`，阵列配置 `SIZE=16, WINDOW_LANES=16, READ_BYTES=16 B`。

1. **矩阵维度与 `ST_CFG1` 预计算**：
   - 隐式矩阵维度：$P = 4 \times 4 = 16$，$Q = 3 \times 3 \times 8 = 72$，$O = 16$。
   - 步进常量：`row_bytes_q = 4 × 8 = 32 B`，`stride_x_bytes_q = 8 B`，`stride_y_bytes_q = 32 B`，`dil_x_bytes_q = 8 B`，`dil_y_bytes_q = 32 B`，`ox_wrap_bytes_q = 32 - 3 × 8 = 8 B`，`kx_wrap_bytes_q = 32 - 2 × 8 = 16 B`，`base_pad_addr_q = 0x1000 - 32 - 8 = 0x0FD8`。
2. **矩阵 Tile 描述符序列**：`ia_loader` 按 16×16 分块沿归约维 $Q$ 顺序提交 5 条 im2col 描述符：
   - Tile 0：`(p0=0, q0=0, rows=16, cols=16, slot=0)` → 命中 `hit_p_zero` 与 `hit_q_tap0`，0 气泡直入 `ST_STREAM`；
   - Tile 1：`(p0=0, q0=16, rows=16, cols=16, slot=1)` → 命中 `saved_p0` 与 Tile 0 首行末缓存的 `saved_qn`，0 气泡直入 `ST_STREAM`；
   - Tile 2～3：依次覆盖 `q0=32` 与 `q0=48`，同样 0 气泡直入；
   - Tile 4：`(p0=0, q0=64, rows=16, cols=8, slot=0)` → 有效列 `t_active_cols = 8`（`q ∈ [64, 71]`）。
3. **Tile 0 内典型行（`row=0` 与 `row=4`）逐拍步进明细**：

| 矩阵行 `p` | 输出坐标 `(oy, ox)` | 局部列 `col` | 卷积核 `(ky, kx)` | 输入坐标 `(iy, ix)` | Padding 判定 | 原图字节地址 / 16B 字偏移 | 步长与掩码 | 缓存访问与 Stage 2 输出 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `p=0` | `(0, 0)` | `0..7` | `(0, 0)` | `(-1, -1)` | `iy < 0` → `is_pad=1` | 不访存 | 8 列 / `0x00FF` | 跳过缓存，直出 8 个 `0` |
| `p=0` | `(0, 0)` | `8..15` | `(0, 1)` | `(-1, 0)` | `iy < 0` → `is_pad=1` | 不访存 | 8 列 / `0x00FF` | 跳过缓存，直出 8 个 `0`；行末缓存 `saved_qn(q=16 -> ky=0,kx=2)` |
| `p=4` | `(1, 0)` | `0..7` | `(0, 0)` | `(0, -1)` | `ix < 0` → `is_pad=1` | 不访存 | 8 列 / `0x00FF` | 跳过缓存，直出 8 个 `0` |
| `p=4` | `(1, 0)` | `8..15` | `(0, 1)` | `(0, 0)` | 合法 → `is_pad=0` | `0x1000` / `byte_off=0` | 8 列 / `0x00FF` | 读缓存行 `0x1000` 低 8 B，校正 `s8+128` 写入 `ia_loader` 行 4 列 `8..15` |
| `p=5` | `(1, 1)` | `0..7` | `(0, 0)` | `(0, 0)` | 合法 → `is_pad=0` | `0x1000` / `byte_off=0` | 8 列 / `0x00FF` | 命中同缓存字，校正后写入 `ia_loader` 行 5 列 `0..7` |
| `p=5` | `(1, 1)` | `8..15` | `(0, 1)` | `(0, 1)` | 合法 → `is_pad=0` | `0x1008` / `byte_off=8` | 8 列 / `0x00FF` | 读缓存字 `0x1000` 高 8 B，校正后写入 `ia_loader` 行 5 列 `8..15` |

4. **下游喂送方式**：在 WS 模式下，`conv_im2col_frontend` 产出的 `wr_slot / wr_row / wr_col_base / wr_data / wr_valid` 直接写入 `ia_loader` 管理的紧凑 IA RAM（写时还原 S8、读时恢复 `input_offset`），`kernel_loader` 并行经线性 DMA 装载 OHWI 权重块，16×16 脉动阵列计算 $A \times B^T$；在 IS 模式下，角色互换，im2col 流送入 `kernel_loader`，输出缓冲完成转置。

### 5.2 实例二：3×3 Depthwise Conv2D（VCE 窗口流）

**配置参数**：输入张量 `H=4, W=4, C=24`（NHWC，S8，`input_base = 0x2000`），卷积核 `Kh=3, Kw=3`（`stride=1, pad=1, dilation=1`），VCE 配置 `TILE=16, PE_COUNT=16, WINDOW_LANES=16, READ_BYTES=16 B`。

1. **按 `TILE = 16` 拆分通道段**：VCE 内部自动迭代两个通道段并分别向前端下发配置：
   - **通道段 0**：`group_offset = 0, group_c = 16`（覆盖通道 `0..15`），`row_bytes_q = 4 × 24 = 96 B`，`base_pad_addr_q = 0x2000 - 96 - 24 = 0x1F88`，$Q = 9 \times 16 = 144$；
   - **通道段 1**：`group_offset = 16, group_c = 8`（覆盖通道 `16..23`），`base_pad_addr_q = 0x2000 + 16 - 96 - 24 = 0x1F98`，$Q = 9 \times 8 = 72$。
2. **窗口描述符与跨 tap 零气泡步进（通道段 0，输出像素 `p=5 (oy=1, ox=1)`）**：
   - `vector_address` 针对 `p=5` 的 9 个卷积核位置依次向 `conv_window_queue` 压入单行描述符 `(p0=5, q0=tap×16, rows=1, cols=16, req_tag=slot_id)`，`req_tag` 轮转指向 `vector_operand_store` 的 4 个 16 通道预取槽（`0..3`）：

| 卷积核位置 `tap` | 窗口描述符 `(p0, q0, rows, cols, tag)` | 连续性缓存命中路径 | 输入坐标 `(iy, ix)` 与起始字节地址 | 缓存字切分与输出拍数 | VCE 消费与 PE 执行 |
| --- | --- | --- | --- | --- | --- |
| `tap=0 (0,0)` | `(5, 0, 1, 16, tag=0)` | `p0` 命中 `saved_pn`；`q0` 命中 `hit_q_tap0`（0 气泡） | `(0, 0)`，`0x2000`（`byte_off=0`） | 16 B 对齐，单拍 `mask=0xFFFF` 完成；后台 `qt_step_q` 生成 `saved_qt1(q=16)` 与 `saved_qt2(q=32)`，并存 `saved_qf(q=0)` | 写入 `operand_store` 槽 0；16 个 `vector_pe` 单拍完成 `tap=0` 乘加并写入 `acc_buf` |
| `tap=1 (0,1)` | `(5, 16, 1, 16, tag=1)` | `p0` 命中 `saved_p0`；`q0` 命中 `saved_qt1`（0 气泡） | `(0, 1)`，`0x2018`（`byte_off=8`） | 跨越 16 B 字边界：`mask_cap` 自动拆为 2 拍（拍 0 读 `0x2010` 高 8 B；拍 1 读 `0x2020` 低 8 B） | 经 `rsp_tag=1` 拼装至槽 1；16 PE 通过同通道前递直接累加至 `acc_buf` |
| `tap=2 (0,2)` | `(5, 32, 1, 16, tag=2)` | 若前序仅 1 拍结束则经 `ST_QT2_CHECK` 1 拍命中 `saved_qt2`，否则直接 0 气泡命中 | `(0, 2)`，`0x2030`（`byte_off=0`） | 16 B 对齐，单拍 `mask=0xFFFF` 完成 | 写入槽 2；16 PE 继续累加 |
| `tap=3..8` | `q0 = 48..128, tag = 3,0,1..` | 依次循环命中 `saved_qt1`（跨行换行差值 `kx_wrap_bytes_q` 自动计入） | `(1,0)..(2,2)` 对应地址 | 按 `byte_off` 自动 1 拍或 2 拍对齐输出 | 末 tap 完成后将 16×32 位快照写入共享 PS 区，通知 `vec_requant` 窄拉取量化 |

   - 当推进至下一像素 `p=6 (oy=1, ox=2)` 的首个有效 tap 时，前端同时命中 `saved_pn`（来自 `p=5` 末尾）与 `saved_qf`（首 tap 快照），整个通道段遍历过程中几乎不触发 Radix-4 除模。

### 5.3 标准 Conv2D 与 Depthwise Conv2D 硬件机制对照

| 比较维度 | 标准 3×3 Conv2D（矩阵引擎） | 3×3 Depthwise Conv2D（VCE 向量引擎） |
| --- | --- | --- |
| 隐式矩阵组织 | 整批提交 `A[P, Q]`（$Q = K_h K_w C_g$），多行多列二维分块 | 每个通道段独立配置 `group_c <= TILE`，单行单 tap 一维窗口请求 |
| 描述符粒度与入口 | `(p0, q0, rows<=16, cols<=16, slot)` 经 `axi_block_dma_arbiter` 与 `conv_pending` 进入前端 | `(p0, q0=tap*group_c, rows=1, cols<=16, req_tag)` 经 4 项 `conv_window_queue` 顺序排队 |
| 通道分组方式 | 软件驱动按输入通道组逐次提交独立硬件任务 | VCE 内部自动按 `TILE=16` 步长迭代 `group_offset`，并按二维 DMA 装载对应权重 |
| 连续性缓存主命中路径 | 沿 $q$ 轴依赖 `saved_qn`、沿 $p$ 轴依赖 `saved_pn`，零气泡衔接 16×16 块 | 额外启用 `saved_qt1 (+1*group_c)`、`saved_qt2 (+2*group_c)`、`saved_qf` 与 `ST_QT2_CHECK`，消除跳过 padding tap 后的除模气泡 |
| Padding 处理 | Stage 0 判定 `is_pad=1`，跳过缓存，Stage 2 直接输出校正零值维持矩阵行完整 | VCE 侧直接跳过越界 tap 不发射窗口描述符（减少无效流量），前端仍保留 `is_pad` 保护 |
| 下游接收与反压 | 写入 `ia_loader`（WS）或 `kernel_loader`（IS），接收侧每拍消费全部有效元素 | 带 2-bit `rsp_tag` 保序交付至 `vector_operand_store` 的 4 组预取槽，支持 `rsp_ready` 停顿保数据 |

## 6. Window Cache 特色设计深度解析

[`conv_windowed_cache.sv`](../rtl/npu/dma/cache/conv_windowed_cache.sv) 与 [`conv_sdp_ram.sv`](../rtl/npu/dma/cache/conv_sdp_ram.sv) 针对卷积滑动窗口的空间与时间局部性设计，在低面积与高时序裕量约束下兼顾高命中率与单周期吞吐。

![Window Cache 特色缓存微架构与滑动窗口实例流程](figures/window_cache_dataflow_and_walkthrough.png)

![Window Cache 3×3 卷积滑动窗口方格阵列推演](figures/window_cache_grid_walkthrough.png)

### 6.1 缓存组织、单周期清零元数据与 1-bit PLRU 替换

- **地址切分与容量组织**：顶层默认 `IM2COL_CACHE_BYTES = 8192`、`CONV_CACHE_WAYS = 2`、`CONV_LINE_BYTES = 128`，构成 `SETS = 32` 组 × 2 路 × 128 字节缓存。32 位字节地址划分为：`[6:0]` 为 7 位行内字节偏移（`LB = 7`），`[11:7]` 为 5 位组索引（`SW = 5`），`[31:12]` 为 20 位标签（`TAG_W = 20`）。参数 `WAYS = 1` 时自动退化为直接映射结构。
- **紧凑元数据与单周期任务清空**：元数据由打包寄存器数组 `valid_q[SETS-1:0][WAYS-1:0]`（默认 64 bit）、`plru_q[SETS-1:0]`（默认 32 bit）以及每路一组同步读 `regfile` Tag RAM（`u_tag_ram`，深度 `SETS`、宽度 `TAG_W`）组成。全部有效位与替换位使用打包数组存储，在每次新任务配置握手（`cfg_valid && cfg_ready`）时单周期同步清零，彻底消除旧版按组循环清零导致的多周期任务启动停顿。
- **空闲路优先 + 1-bit PLRU 替换策略**：发生缓存缺失或预取分配时，替换选择逻辑优先分配无效路（`!valid_ways[0] -> Way 0`，否则 `!valid_ways[1] -> Way 1`）；当两路均有效时，直接选取 `plru_q[set]` 指向的较久未用路作为牺牲路。每次命中（`l1_hit`）或填充完成（`fill_complete`）后，立即将 `plru_q[set]` 置为 `~way[0]`，确保最新访问的路受保护。

### 6.2 `conv_sdp_ram` 非对称读写宽度多 Bank 同步存储

[`conv_sdp_ram.sv`](../rtl/npu/dma/cache/conv_sdp_ram.sv) 实现读写宽度解耦的同步数据体（写口匹配 `BUS_WIDTH = 64 bit`，读口匹配 `READ_WIDTH = 128 bit`）：

- 存储地址统一以 32 位字为单位（`DEPTH = SETS * (LINE_BYTES / 4)`，默认 `32 × 32 = 1024` 字）。内部按 `p_words = max(WRITE_WIDTH, READ_WIDTH) / 32 = 4` 切分为 4 个 32 位同步 bank（`smic40_sram_1r1w` 或 `regfile`），每个 bank 深度为 `DEPTH / 4 = 256` 字，总物理存储容量恒等于 `DEPTH × 32 bit`（每路 4 KiB，两路共 8 KiB）。
- 写入时按 `wr_addr` 的低位选择所属的 2 个 32 位 bank 写入 64 位 AXI4 返回数据，并通过 4 位/bank 的 `wr_strb` 支持按字节精确更新；读取时并行读出全部 4 个 bank 形成 128 位原始缓存字（支持 `WINDOW_LANES = 16` 满宽返回）。`conv_windowed_cache` 在 `fill_st_q == FILL_DATA && span_rsp_valid` 写回期间自动暂停新需求读（`req_accept_blocked`），从控制逻辑上杜绝同地址读写冲突。

### 6.3 顺序预取策略、需求晋升与零整行缓冲填充

- **两项顺序预取与触发条件**：每次需求缺失（`l1_launch_miss`）启动填充时，若 `prefetch_q = 1` 且非旁路模式，硬件同时计算后续两条缓存行地址 `pf_next1_addr = l1_line_addr + LINE_BYTES` 与 `pf_next2_addr = l1_line_addr + 2 * LINE_BYTES`，在未越过张量末地址 `end_q` 时写入 2 项预取队列 `pf_addr_q[0..1]`。当缓存空闲（`!fill_busy && !fill_replay_rd_q && !l1_valid_q && !req_valid && !pf_probe_q`）时，自动触发 1 拍标签探针 `pf_probe_fire` 查询 `u_tag_ram`；若未命中（`!pf_hit`）则启动后台顺序预取，并在填充完成后将行地址记录至 `pf_last_line_q`。此后每当需求流命中 `pf_last_line_q` 时，硬件自动将下一条 `+1` 缓存行压入 `pf_addr_q[0]`，维持滑动窗口前瞻预取链不断流。
- **在途预取需求晋升（Demand Promotion）**：若前台需求缺失的地址恰好命中正在后台执行的预取行（`l1_matches_pf_fill`），硬件置位 `l1_promote_pf` 将 `fill_for_demand_q` 升级为 1，直接复用该笔在途 AXI4 突发而不重复发起总线读取。
- **流式直写与零整行缓冲寄存器**：填充数据由 `conv_axi_span_reader`（`u_span`）按合法张量区间 `[base_q, end_q)` 与 4 KiB 边界精确裁剪后逐拍返回，并直接写入 `u_data_ram`，不设置 128 字节整行组装寄存器。若是前台需求发起的填充（`fill_started_demand_q = 1`），返回拍中命中目标 128 位字的拍数据同步锁存至单字寄存器 `fill_demand_word_q`，末拍完成后由 `fill_retire_direct` 直接输出至解耦出口寄存器 `rsp_data_q`；若是半途晋升的预取填充（`fill_started_demand_q = 0`），无错完成末拍后置位 `fill_replay_rd_q`，在下一周期从 `u_data_ram` 执行 1 拍同步重放读取并返回，兼顾低触发器开销与数据完整性。

### 6.4 `conv_window_queue` 保序交付与 `s16_window_coalesce`

[`conv_window_queue.sv`](../rtl/npu/dma/window/conv_window_queue.sv) 为 VCE 深度卷积与空间池化提供深度为 4（`DEPTH = 4`）的有序描述符队列与标签追踪机制：

- **预取准备寄存器与末拍零气泡接力**：队列内部通过异步读 `regfile` 保存各条描述符的 `(p0, q0, cols)`，并在前一项发射的同时经 `conv_window_data_select` 提前装载下一项至准备寄存器 `descriptor_prepared_data` / `descriptor_prepared_cols`；`frontend_valid` 同时判断在途槽位空余（`frontend_slot_available`）与当前在途窗口末拍握手（`frontend_tail_accept`），允许在连续单拍窗口下每周期无缝发射新描述符。
- **目标标签保序维护**：`u_tags` 按入队指针 `tail` 记录每条请求的 `req_tag`（标识 `vector_operand_store` 目标预取槽），出队侧始终以队首指针 `head` 驱动 `rsp_tag`，直至 `retire = rsp_valid && rsp_ready && rsp_last` 完成后才递增 `head`，确保多拍响应与错误响应均严格按请求顺序交付至正确目标槽位。
- **S16 跨字旋转合并（`s16_window_coalesce`）**：16 位输入模式下，单条 128 位缓存字最多承载 8 个 S16 元素，跨字请求易产生不足 `LANES` 的碎片响应。`s16_window_coalesce` 维护双倍深度缓冲 `data_q[2*LANES]` 与 `mask_q`，在 `LANES = 8` 时通过模 8 桶形旋转将相邻两拍碎片无缝拼装为满宽 8 元素响应后再交付下游；S8 模式下该模块纯组合直通，零额外延迟。

## 7. 3×3 滑动窗口步进命中、预取与替换实例流程

基于默认窗口缓存配置（`32 sets × 2 ways × 128 B = 8 KiB`，`LB=7, SW=5, TAG_W=20`，`READ_WIDTH=128 bit`，`BUS_WIDTH=64 bit`），假设输入张量为 `H=40, W=8, C=32`（NHWC，S8，基址 `0x1000_0000`，张量区间 `[0x1000_0000, 0x1000_2800)`），执行无填充 3×3 滑动窗口（`stride=1`）。每行图像占 `8 × 32 = 256 B = 2` 条缓存行，各关键缓存行映射如下：

- 图像行 `iy=0`：`Line 0`（`0x1000_0000`, `Set 0, Tag 0x10000`）、`Line 1`（`0x1000_0080`, `Set 1, Tag 0x10000`）；
- 图像行 `iy=1`：`Line 2`（`0x1000_0100`, `Set 2, Tag 0x10000`）、`Line 3`（`0x1000_0180`, `Set 3, Tag 0x10000`）；
- 图像行 `iy=2`：`Line 4`（`0x1000_0200`, `Set 4, Tag 0x10000`）、`Line 5`（`0x1000_0280`, `Set 5, Tag 0x10000`）；
- 图像行 `iy=16`：`Line 32`（`0x1000_1000`, `Set 0, Tag 0x10001`）；
- 图像行 `iy=32`：`Line 64`（`0x1000_2000`, `Set 0, Tag 0x10002`）。

完整步进状态演进如下：

| 阶段 | 窗口坐标与访问地址 | 缓存组与标签 | 缓存行为与状态机流转 | 元数据与预取队列变化 |
| --- | --- | --- | --- | --- |
| 1. 任务初始化 | `cfg_valid && cfg_ready` | 全部 32 组 | 单周期清零全部有效位与替换位 | `valid_q[0..31] = 2'b00`，`plru_q[0..31] = 0`，`pf_valid_q = 2'b00` |
| 2. 窗口 `(oy=0, ox=0)` 冷缺失 | 访问 `(iy=0, ix=0)`：`0x1000_0000`（`Line 0`） | `Set 0`, `Tag 0x10000` | `valid_q[0]=2'b00` → `l1_launch_miss`，选空闲 Way 0；`u_span` 发起 16 拍 64 位 AXI4 突发流式写入 `u_data_ram[0]`，同时锁存目标 128 位字至 `fill_demand_word_q`，末拍 `fill_retire_direct` 直出 | `valid_q[0]=2'b01`，`plru_q[0]=1`（保护 Way 0）；自动入队顺序预取 `pf_addr_q[0]=Line 1`，`pf_addr_q[1]=Line 2` |
| 3. 后台顺序预取与需求晋升 | 间隙触发 `pf_probe_fire` 预取 `Line 1`；窗口推进至 `(iy=0, ix=4)` 命中 `0x1000_0080` | `Set 1`, `Tag 0x10000` | 预取填充 `Line 1`（`fill_started_demand_q=0`）进行中遇到同地址需求缺失，触发 `l1_matches_pf_fill` → `l1_promote_pf` 晋升为需求填充，不重复发 AXI 读；末拍完成后经 1 拍 `fill_replay_rd_q` 从 `u_data_ram` 重放返回 | `valid_q[1]=2'b01`，`plru_q[1]=1`；后续 `Line 2` 由后台预取完成并记入 `pf_last_line_q = Line 2` |
| 4. 水平滑窗满速命中 | 窗口沿 `ox=0 → 1 → 2` 扫描 `iy ∈ {0,1,2}` | `Set 0..5`, `Tag 0x10000` | 相邻窗口横向重叠 6 个像素（192 B），全部命中已驻留的 `Line 0..5`，`l1_hit = 1` 维持 1 beat/cycle 满吞吐；命中 `pf_last_line_q` 时自动触发下一条 `+1` 行预取 | 每次命中刷新 `plru_q[set] <= ~l1_hit_way`；`pf_addr_q[0]` 自动前瞻压入 `Line 3` 及后续行 |
| 5. 垂直滑窗行复用 | 窗口下移至 `oy=1`，覆盖 `iy ∈ {1,2,3}` | `Set 2..7`, `Tag 0x10000` | 顶部 `iy=1, 2`（`Line 2..5`）已完整常驻缓存直接命中，仅底行 `iy=3`（`Line 6..7`）由顺序预取或缺失拉取，整层外部总线读流量逼近 1 倍原图大小 | `valid_q[6..7]` 依次置位，旧行 `Line 0..1` 暂留 `Set 0..1` Way 0 |
| 6. 同组双路填满 | 扫描至 `iy=16` 访问 `0x1000_1000`（`Line 32`） | `Set 0`, `Tag 0x10001` | `Set 0` Way 0 为 `Line 0`，Way 1 空闲（`valid_q[0]=2'b01`），直接分配 Way 1 填充，无淘汰开销 | `valid_q[0]=2'b11`，`plru_q[0]=0`（指向较久未用的 Way 0） |
| 7. 1-bit PLRU 冲突替换 | 扫描至 `iy=32` 访问 `0x1000_2000`（`Line 64`） | `Set 0`, `Tag 0x10002` | `Set 0` 两路皆满，替换选择读取 `l1_plru_q == 0`，精准淘汰早已退出滑动窗口的 `Line 0`（Way 0），保留较近的 `Line 32`（Way 1） | `u_tag_ram[0][0] <= 0x10002`，`valid_q[0]=2'b11`，`plru_q[0]=1` |

## 8. 任务配置、分块描述符与返回宽度规范

### 8.1 任务配置接口

`conv_cfg_valid && conv_cfg_ready` 接受任务上下文。顶层在初始化阶段提交配置；普通 GEMM 也提交 `conv_enable=0`，建立该任务的读取模式与分配范围。配置握手发生时，各客户端没有待提交的描述符。

| 字段 | 含义 |
|---|---|
| `conv_enable` | 本任务是否启用图像窗口展开读取 |
| `dma_range_enable` | 向量任务是否启用线性读四区间范围保护，与 `conv_enable` 共同生成内部 `job_read_guard` |
| `conv_cfg` | 输入地址、输入与输出尺寸、卷积核、stride、dilation、padding、通道组、offset、缓存旁路及预取配置 |
| `conv_sched_r` | 空间复用数 R，供几何预测使用 |
| `conv_sched_groups` | WS 输出通道组数；IS 使用 0 |
| `conv_range_base[4]` / `conv_range_end[4]` | 权重、bias、multiplier、shift 的真实半开地址区间，末端使用 33 位 |
| `conv_error` | 描述符、几何、前端或读取错误 |
| `conv_busy` | 图像描述符、窗口队列、前端或输出缓冲仍有工作 |

仲裁器要求已接收命令、暂存描述符和当前授予全部释放；`axi_dual_block_dma` 通过寄存信号 `configuration_available_q` 确认读通道、完成脉冲及前端配置端口全部空闲后，才置高 `conv_cfg_ready` 接受下一任务。配置字段在握手时保存，后续外部配置变化不影响执行中的上下文。一次硬件 START 对应一个任务；驱动逐 batch、逐输入通道组提交需要拆分的普通卷积任务，VCE 在自己的任务内推进 DW 通道组。新的图像任务单周期清除缓存有效位，执行期间输入数据与权重保持稳定。

### 8.2 分块描述符与连续执行

客户端使用 `req/granted/start/busy/done` 提交命令，仲裁器将字段寄存后交给 `axi_dual_block_dma`。

| 字段 | 线性矩阵描述符 | im2col 描述符 |
|---|---|---|
| `rd_im2col` | 0 | 1 |
| `rd_base_addr / rd_row_stride` | 矩阵地址与字节行距 | 原图地址由任务配置与坐标计算 |
| `rd_p0 / rd_q0` | 无需使用 | 起始空间位置与归约位置 |
| `rd_group` | 无需使用 | 调度输出组号，供未来使用预测 |
| `rd_rows_to_read` | 矩阵行数 | 1～`IM2COL_SIZE` 个空间行 |
| `rd_valid_cols` / `rd_image_columns` | 线性有效列数 | 仲裁器预计算并在命令寄存级保存 1～`IM2COL_SIZE` 有效列数 |
| `rd_slot_id` | 目标 buffer slot | 目标 buffer slot |
| `rd_wide_im2col` | 无需使用 | 允许按 `WINDOW_LANES` 返回矩阵元素 |
| `rd_use_16bits / rd_lhs_zp` | 线性数据格式与 offset | 返回经过校正的 S16 元素 |
| `rd_bypass_guard` | 客户端为 `C_DW` 时由仲裁器自动置 1，旁路四区间保护 | 无需使用 |

`IM2COL_SIZE` 等于阵列 `SIZE`。用于分组 bias 的 `SHARED_DMA_SIZE=4*SIZE` 只扩大通用 DMA 的维度范围；`SIZE=16` 的 im2col 块最多包含 16 行和 16 列。DMA 在接受 im2col 描述符时经 `conv_pending` 寄存一级后送入 `conv_im2col_frontend`，隔离跨模块控制路径。行数为零、超过块高、图像模式未启用或配置非法时，描述符以错误完成并阻止有效原图请求。

普通读请求优先顺序为 `C_DW`（向量线性读或非向量任务期间的 `npu_fusion_add` 残差张量预取）、`C_KERNEL`、`C_QUANT`、`C_BIAS`、`C_IA`，窗口请求 `C_WINDOW` 在普通描述符空闲时进入 `conv_window_queue`。普通卷积最多保留两条未完成描述符；非卷积线性任务在途上限为四条（kernel 最多两条，其余线性客户端各最多一条）。仲裁器同时输出未计入同周期中止条件的 `o_kernel_eligible`，供顶层并行计算权重命令接收资格。

`axi_linear_block_dma` 在读路径上将 32 位地址更新拆分为 16+16 位进位选择结构，将末次 AR 判定 `rd_issue_all_rows_q` 与读响应前拍计数 `rd_rsp_prev_beat_cnt` 寄存化，并把多行连续合并节拍计算拆分为单拍快路径与两拍 8×8 部分积流水（`RD_ISSUE_MERGE_LO`、`RD_ISSUE_MERGE_HI`）。线性 AR 与线性 W 通道在 `axi_dual_block_dma` 中分别经由两项寄存队列 `dma_register_buffer`（`u_read_address_buffer`、`u_write_data_buffer`）隔离，再进入 `conv_axi_read_guard` 与 `axi_write_page_guard`。

### 8.3 返回宽度与出口解耦缓冲

顶层设置 `MATRIX_INPUT_LANES=max(WINDOW_LANES, BUS_WIDTH/8)`。线性 DMA 的实际数据来自外部 AXI 或片上 Scratchpad 读拍；窗口命中数据来自独立的同步缓存读口，外部 AXI64 与内部 128 位缓存读取可以并行存在。

| 返回路径 | SIZE=16、WINDOW_LANES=16 时的元素上限 |
|---|---|
| S8 窗口宽输出 | 每拍 16 个经过校正的 S16 元素 |
| S16 原始窗口 | 每个 128 位缓存字最多 8 个元素，启用 `p_s16_window_coalesce` 时由 `s16_window_coalesce` 合并跨字响应 |
| Kernel im2col | 允许完整窗口宽度 |
| IA 紧凑 im2col | `run_compact` 有效时允许完整窗口宽度 |
| IA 非紧凑 im2col | 每拍最多 `BUS_WIDTH/8` 个元素 |
| 线性 S8/S16 | 分别由总线拍的字节数、半字数限制 |

`axi_dual_block_dma` 在图像前端出口设置两槽寄存就绪缓冲（`fe_output_*` 与 `fe_skid_*`），使送往 `conv_im2col_frontend` 的 `wr_ready` 由 `!fe_skid_valid` 纯寄存器驱动，切断 `s16_window_coalesce` 到前端的组合反压路径。普通 im2col 描述符在最后一拍矩阵数据离开前端输出缓冲后发布 `conv_done_r`，释放其客户端在途状态；切换至线性读取时，DMA 等待前端、输出缓冲、窗口队列、读保护器与 AXI 读复用器全部空闲。

## 9. 分配区间保护与错误处理

普通线性读取（权重、bias、量化参数以及残差张量）经 `u_read_address_buffer` 进入 `conv_axi_read_guard`。该模块参数 `SPLIT_GEMM_4K=1'b1`，在未启用四区间保护（`enable=0`）时保持页内突发直通并对跨 4 KiB 页突发按页拆分；在启用保护（`job_read_guard=1`）时，按四个已保存的半开分配区间 `cfg_base[0..3]` 与 33 位 `cfg_end[0..3]` 判断整段合法性，边界请求拆分为单字或单字节读取并对区间外字节补零。

对于 `C_DW` 客户端的线性读请求，仲裁器置高 `rd_dma_bypass_guard_q`，经 `axi_linear_block_dma` 的 `m_axi_ar_bypass_guard` 和 `u_read_address_buffer` 送入 `conv_axi_read_guard.s_bypass_guard`。当 `s_bypass_guard=1` 时，`fast_legal` 跳过四区间匹配检查，字级回退路径在 `!addr_q[32]` 条件下同样按整字放行，同时保留 AXI 格式检查与 4 KiB 跨页拆分语义。

图像读取由窗口前端、原始数据缓存及 span reader 按真实输入范围产生；padding 由本地零值处理。两类读取经 `conv_axi_read_mux` 连接到 `npu_top` 的 AXI4 读主口。AR 被阻塞时保持地址及突发字段，返回归属来自已接受的请求。总线错误使仲裁器立即阻止新命令；已经接受的 R/W/B 事务继续完成。暂存且尚未进入 DMA 的描述符可以取消，在途计数同时处理完成与取消事件。

内部 `rd_done` 在成功和失败时都释放命令。图像任务发生读取错误时，IA/kernel 的成功完成信号保持无效，部分写入的 tile 不发布为可用。顶层等待 DMA、窗口前端和可选 operand cache 空闲后清理任务状态，再报告错误。调用方丢弃失败任务的输出，后续任务可重新配置并执行。

## 10. `0xF000_0000` 片上地址窗拦截与读写协作

在 `npu_axil_top` 中，`npu_top` 的 AXI4 读通道先与命令流预取器 `npu_cmd_fetcher` 复用为 `int_m_axi_ar*`/`int_m_axi_r*`，再与 `npu_top` 的 AXI4 写通道 `int_m_axi_aw*`/`w*`/`b*` 一同接入 `npu_local_sram_router`。

`npu_local_sram_router` 本身不实例化独立物理 SRAM，而是将命中片上地址窗的 AXI4 读写事务直接桥接至 `npu_top` 内部统一物理 SRAM 池的 128 位 Scratchpad 端口（`o_sp_rd_en/addr`、`i_sp_rd_data`、`o_sp_wr_en/addr/data/mask`），其余地址以零气泡直通外部 AXI4 互连。具体协作机制如下：

1. **动态地址窗判定**：片上窗口基址参数 `LOCAL_BASE_ADDR` 固定为 `32'hF000_0000`，有效容量由寄存器输入 `i_local_sram_bytes`（来自 `cfg_shared_scratch_bytes_reg`）与上限参数 `LOCAL_SRAM_BYTES`（`SHARED_CAPABLE` 时等于 `SHARED_TOTAL_BYTES`）取较小值得到 `eff_sram_bytes`。当 `eff_sram_bytes != 0` 且请求地址落入 `[0xF000_0000, 0xF000_0000 + eff_sram_bytes)` 时判定为片上命中；当 `i_local_sram_bytes == 0` 时完全关闭拦截，全部共享存储块归 IA/PS 使用。
2. **保序读写队列与位宽桥接**：读路径与写路径各维护 8 项顺序队列（`RD_Q_DEPTH=8`、`WR_Q_DEPTH=8`），按 AR/AW 接收顺序记录每笔事务归属片上还是外部总线，保证混合访问时的 AXI4 响应顺序一致。片上读命中时以 1 拍同步读返回，根据 64 位字地址最低位 `loc_r_lane_q` 从 128 位 `i_sp_rd_data` 中选取低 64 位或高 64 位并返回 `RRESP=2'b00`；片上写命中时支持零等待突发写入，将 64 位 `s_axi_wdata` 复制到 128 位写数据并按字地址最低位把 8 位 `s_axi_wstrb` 映射至 16 位 `o_sp_wr_mask` 的高半部或低半部，末拍完成后返回 `BRESP=2'b00`。
3. **与 DMA 及读保护器的端到端协作**：
   - **卷积输入与输出驻留片上**：当中间特征图固定在 `0xF000_0000` 地址窗内时，`conv_im2col_frontend` 发出的原图读突发经 `conv_axi_read_mux` 送出，`oa_writer` 发出的写回突发经 `axi_write_page_guard` 送出，二者在 `npu_local_sram_router` 处被透明拦截并直连片上统一 SRAM 池。
   - **写回融合残差预取与 `bypass_guard` 协同**：在 Conv2D + `ADD_S8` 写回融合任务中，`conv_enable=1` 会使 `conv_axi_read_guard` 开启四区间保护，而残差张量 B 的地址常位于 `0xF000_0000` 片上地址窗内（不在权重、bias、multiplier、shift 四个区间中）。`npu_fusion_add` 通过 `npu_top` 复用的 `C_DW` 通道发起残差预取，`axi_block_dma_arbiter` 自动置高 `rd_dma_bypass_guard_q`，经 `axi_linear_block_dma` 和 `u_read_address_buffer` 传至 `conv_axi_read_guard.s_bypass_guard`，使该读突发绕过四区间裁剪并保持 4 KiB 页对齐，随后由 `npu_local_sram_router` 拦截并高速读出片上残差数据。
   - **时钟门控协同**：在 `npu_axil_top` 中，当片上 Scratchpad 读使能 `sp_sram_rd_en` 或写使能 `sp_sram_wr_en` 有效时，时钟门控保持 `npu_core_clk` 开启，确保桥接访问与 NPU 内部同步存储正常完成。

## 11. 整项任务的单次完成

描述符完成和整项任务完成分别使用独立状态。对普通 Conv，`conv_task_idle` 要求 `dma_idle && !conv_busy`；最终 DONE 和下一任务接收等待全部图像读取与后台预取结束。IA/kernel 预取状态和可选 operand cache 的物理空闲状态也参与普通任务的完成条件。

`operand_completion_seen` 用于全部普通矩阵与 Conv 任务。控制器完成、上述存储状态空闲且尚未接受该完成时，顶层发布 `done_valid`。外部 `done_ready` 接受后置位该状态，直到控制器撤销完成信号后清零。控制器寄存尾拍、外部背压和后台预取排空共同受此规则处理，每项任务只有一次完成接收。

可选 `OPERAND_CACHE` 的 `idle` 包含请求、在途队列、元数据提交、flush 和待提交 AR。读取请求尚未完成时，时钟保持运行以接收尾部响应。VCE 的任务完成由向量执行器及其结果队列、共享量化返回和写回状态共同管理。

## 12. 容量与软件规划

图像缓存按原始地址保存数据，IA RAM 按计算 tile 保存流式操作数。共享 RAM 的总容量为 `SHARED_BANK_BYTES * SHARED_BANK_COUNT`；支持将顶部若干存储块动态划归 `0xF000_0000` 片上 Scratchpad，其余存储块按软件配置分配给 IA 与完整 INT32 部分和。每个 bank 每周期最多接受一次读和一次写。

紧凑 S8 的 16×16 tile 占 256 B，双缓冲需要 `512R` B；S16 tile 占 512 B，双缓冲需要 `1024R` B。已经校正的 S8 im2col 流在紧凑 IA 写入时恢复原始 S8，读取时恢复 offset。部分和采用 RAW32 固定地址存储。

| 数据区域 | 配置方式 |
|---|---|
| IA/PS/Scratchpad 统一共享存储 | bank 大小乘以物理 bank 总数，通过寄存器动态分区 |
| 原始输入窗口数据 | `IM2COL_CACHE_BYTES`，顶层默认 8192 B |
| 窗口缓存元数据与队列 | 按组数、路数、行长和队列深度实例化 |
| 输出、参数和结果缓冲 | 按阵列、向量和量化配置实例化 |

[`scripts/capacity`](../scripts/capacity) 以当前源码展开结果核对 RAM、ROM、缓冲、队列和控制状态。容量报告同时保存参数与来源哈希。

核尺寸、图像尺寸、stride、dilation、padding、通道组和 offset 按任务配置。缓存容量、路数、行长、返回宽度和 PE 数量在构建时选择。`dsa_conv_s8_config_t.dataflow_mode` 使用 0=WS、1=IS、2=AUTO；生产规划器联合选择数据流、IA bank 数、Scratchpad 分区、R/W 和 PS 执行方式。TFLM Prepare 保存这些配置，Invoke 提交任务。

普通 S8 Conv 入口检查核高宽与输入输出尺寸、地址区间及 `kernel_h * kernel_w * group_c <= 65535`，input offset 范围为 −127～128。`CONV_CAPS` 的高 16 位为版本，低位表示 S8 Conv、精确窄读和 IS 支持。驱动在 START 前检查能力与资源，未启动的受限形状可由软件处理。DW、池化及其他向量任务使用 VCE 入口。

## 13. 验证入口

测试由独立数值参考、实际返回坐标和 AXI 事务共同检查。源码、配置、输入、期望输出和运行日志保存在各测试输出目录。

| 测试入口 | 覆盖内容 |
|---|---|
| [窗口前端](../verif/conv/cases/conv_frontend/README.md) | 动态几何、跨行、尾部、S8/S16、宽窄返回和错误恢复 |
| [同步缓存流水](../verif/cache/cases/cache_pipeline/README.md) | 32/64/128 位读取、需求队列、同步 RAM、连续命中和背压 |
| [DMA 描述符准备](../verif/dma/cases/dma_registered_issue/README.md) | 注册请求、线性与图像切换、后台预取、完成时序和取消 |
| [窗口描述符队列](../verif/dma/window_queue/run.py) | 连续请求、响应标签、随机反压和错误排空 |
| [共享 DMA](../verif/conv/cases/conv_dma/README.md) | WS/IS 描述符、部分有效拍、padding、范围保护与客户端切换 |
| [缓存配置与驱动](../verif/conv/cases/im2col_cache_config/README.md) | 缓存几何、容量查询、连续计划复用与图像成本估算 |
| [向量执行器](../verif/vector/engine/README.md) | DW 窗口消费、共享量化、通道尾部、跨组执行和写回 |

独立算子性能与完整模型结果见 [DW 共享量化与性能比较](dw_shared_quant_20261121.md)。各结果使用其记录的硬件参数、内存时序和计时区间。
