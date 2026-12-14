# block_dma 矩阵与 im2col 接口

## 1. 模块职责与默认配置

共享 `block_dma` 接收矩阵分块描述符。普通 GEMM 描述符读取外部矩阵或片上 Scratchpad；Conv 描述符根据原始 NHWC 图像生成隐式输入矩阵。`ia_loader` 和 `kernel_loader` 提交矩阵坐标并接收元素流，图像几何、原始数据缓存、读写保护及 AXI 访问由 DMA 与片上地址路由层共同管理。

WS Conv 由 `ia_loader` 请求 im2col，IS Conv 由 `kernel_loader` 请求 im2col。DW 与空间池化通过带标签的窗口接口使用同一前端和缓存。写回融合模块 `npu_fusion_add` 在非向量任务期间复用仲裁器的 `C_DW` 线性读通道预取残差张量，并与 `0xF000_0000` 片上地址窗协作。

| 模块 | 源码路径 | 职责 |
|---|---|---|
| `axi_block_dma_arbiter` | `rtl/npu/dma/block/axi_block_dma_arbiter.sv` | 客户端仲裁、描述符寄存、返回标签、在途计数、`C_DW` 保护旁路标记与错误排空 |
| `axi_dual_block_dma` | `rtl/npu/dma/block/axi_dual_block_dma.sv` | 线性与 im2col 描述符执行、前端配置、读地址与写数据缓冲、读写保护与 AXI 读复用 |
| `axi_linear_block_dma` / `axi_write_page_guard` | `rtl/npu/dma/block/axi_linear_block_dma.sv` | 线性读写、多在途请求、行合并、4 KiB 边界分段、保护旁路随路传递与写回 |
| `conv_axi_read_guard` | `rtl/npu/conv/axi_read/conv_axi_read_guard.sv` | 卷积四区间有效字节保护、尾部补零、4 KiB 边界拆分与 `s_bypass_guard` 旁路放行 |
| `conv_axi_read_mux` | `rtl/npu/conv/axi_read/conv_axi_read_datapath.sv` | 线性读保护通道与图像前端缓存通道的按突发 AXI 读复用 |
| `conv_im2col_frontend` | `rtl/npu/conv/im2col/conv_im2col_frontend.sv` | 双级流水坐标步进、边界判断、padding、原始字选择、offset 校正与对齐输出 |
| `conv_windowed_cache` | `rtl/npu/dma/cache/conv_windowed_cache.sv` | 原始图像两路组相联缓存、1-bit PLRU 替换、两项顺序预取与需求合并 |
| `conv_sdp_ram` | `rtl/npu/dma/cache/conv_sdp_ram.sv` | 具有独立读写宽度的同步缓存数据存储 |
| `conv_window_queue` | `rtl/npu/dma/window/conv_window_queue.sv` | VCE 窗口描述符队列、目标标签与响应顺序维护 |
| `npu_local_sram_router` | `rtl/axi_top/npu_local_sram_router.sv` | `0xF000_0000` 片上地址窗拦截、64 位与 128 位协议桥接及外部 AXI 直通 |
| `ia_loader` / `kernel_loader` | `rtl/npu/loaders/` | 按有效元素掩码接收矩阵行并管理计算缓冲 |
| `npu_top` / `npu_axil_top` | `rtl/npu/top/npu_top.sv`、`rtl/axi_top/npu_axil_top.sv` | 任务配置、WS/IS 角色、`C_DW` 读通道复用、片上地址路由集成与整项任务完成控制 |

`SIZE=16` 的顶层参数默认配置 `IM2COL_CACHE_BYTES=8192`、`CONV_CACHE_WAYS=2`、`CONV_LINE_BYTES=128`，即 `32 sets × 2 ways × 128 B = 8 KiB` 的图像缓存，缓存组数按容量、路数和行长计算。顶层默认 `VECTOR_PE_COUNT=min(SIZE, 16)`，`WINDOW_LANES` 在 `VECTOR_PE_COUNT >= 16` 时取 16，否则取 `BUS_WIDTH/8`。构建默认值与统一共享存储分配见 [硬件架构](architecture.md)，指定比较配置见 [DW 共享量化与性能比较](dw_shared_quant_20261121.md)。

## 2. 读写数据路径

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

## 3. 数学矩阵与 WS/IS 映射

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

## 4. 任务配置接口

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

仲裁器要求已接收命令、暂存描述符和当前授予全部释放；`axi_dual_block_dma` 通过寄存信号 `configuration_available_q` 确认读通道、完成脉冲及前端配置端口全部空闲后，才置高 `conv_cfg_ready` 接受下一任务。配置字段在握手时保存，后续外部配置变化不影响执行中的上下文。

一次硬件 START 对应一个任务。驱动逐 batch、逐输入通道组提交需要拆分的普通卷积任务；VCE 在自己的任务内推进 DW 通道组。新的图像任务清除缓存有效位和原始字保持状态，执行期间输入数据与权重保持稳定。

## 5. 分块描述符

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

`IM2COL_SIZE` 等于阵列 `SIZE`。用于分组 bias 的 `SHARED_DMA_SIZE=4*SIZE` 只扩大通用 DMA 的维度范围；`SIZE=16` 的 im2col 块最多包含 16 行和 16 列。

DMA 在接受 im2col 描述符时保存 `p0`、`q0`、行列数、输出组号、slot、返回标签和宽输出选择，并通过 `conv_pending` 寄存一级后送入 `conv_im2col_frontend`，隔离跨模块控制路径。行数为零、超过块高、图像模式未启用或配置非法时，描述符以错误完成，并阻止有效原图请求。

## 6. 返回宽度与有效元素

矩阵返回使用 `wr_slot / wr_row / wr_col_base / wr_data[] / wr_valid[] / wr_use_16bits`。VCE 窗口返回使用对应的 tag、列坐标、元素掩码和末拍标志。行号和列号均以矩阵元素为单位。

顶层设置 `MATRIX_INPUT_LANES=max(WINDOW_LANES, BUS_WIDTH/8)`。线性 DMA 的实际数据来自外部 AXI 或片上 Scratchpad 读拍；窗口命中数据来自独立的同步缓存读口。因此，外部 AXI64 与内部 128 位缓存读取可以同时存在。

| 返回路径 | SIZE=16、WINDOW_LANES=16 时的元素上限 |
|---|---|
| S8 窗口宽输出 | 每拍 16 个经过校正的 S16 元素 |
| S16 原始窗口 | 每个 128 位缓存字最多 8 个元素，启用 `p_s16_window_coalesce` 时由 `s16_window_coalesce` 合并跨字响应 |
| Kernel im2col | 允许完整窗口宽度 |
| IA 紧凑 im2col | `run_compact` 有效时允许完整窗口宽度 |
| IA 非紧凑 im2col | 每拍最多 `BUS_WIDTH/8` 个元素 |
| 线性 S8/S16 | 分别由总线拍的字节数、半字数限制 |

`tile_narrow` 在描述符接受时保存；窄输出限制本拍有效元素数，缓存仍按已配置的原始字宽读取。原始字边界、卷积核位置边界、有效通道数和请求尾部可以形成部分有效的数据拍。加载器按实际有效掩码推进列坐标，只有有效元素覆盖该行最后一列时才提交完整行。

`axi_dual_block_dma` 在图像前端出口设置两槽寄存就绪缓冲（`fe_output_*` 与 `fe_skid_*`），使送往 `conv_im2col_frontend` 的 `wr_ready` 由 `!fe_skid_valid` 纯寄存器驱动，切断 `s16_window_coalesce` 到前端的组合反压路径。矩阵 buffer 接收接口每周期消费所有有效元素；VCE 窗口接口具有 `rsp_ready`，停顿时保持数据、tag、掩码和末拍标志。描述符完成在末拍数据交付后发布。

## 7. 描述符准备与连续执行

普通读请求经过两个保存阶段：仲裁器保存客户端与矩阵字段，`axi_dual_block_dma` 再经 `conv_pending` 寄存一级后交给图像前端。普通卷积最多保留两条未完成描述符，可以在当前描述符执行期间准备下一条。非卷积线性任务的描述符在途上限为四条；kernel 客户端最多两条，其余线性客户端各最多一条。描述符数量与 AXI 读事务数量分别统计。仲裁器同时输出未计入同周期中止条件的 `o_kernel_eligible`，供顶层并行计算权重命令接收资格。

请求优先顺序为 `C_DW`（向量线性读或非向量任务期间的 `npu_fusion_add` 残差张量预取）、`C_KERNEL`、`C_QUANT`、`C_BIAS`、`C_IA`，窗口请求 `C_WINDOW` 在普通描述符空闲时进入独立队列。VCE 窗口队列默认有四项，每项保留请求坐标、长度和目标标签。队列提前读取下一项；当前项完成或直接接收新项时可以连续交付。没有其他客户端竞争且各级就绪时，窗口仲裁可以每周期接受一条请求。

`axi_linear_block_dma` 在读路径上将 32 位地址更新拆分为 16+16 位进位选择结构，将末次 AR 判定 `rd_issue_all_rows_q` 与读响应前拍计数 `rd_rsp_prev_beat_cnt` 寄存化，并把多行连续合并节拍计算拆分为单拍快路径与两拍 8×8 部分积流水（`RD_ISSUE_MERGE_LO`、`RD_ISSUE_MERGE_HI`）。线性 AR 与线性 W 通道在 `axi_dual_block_dma` 中分别经由两项寄存队列 `dma_register_buffer`（`u_read_address_buffer`、`u_write_data_buffer`）隔离，再进入 `conv_axi_read_guard` 与 `axi_write_page_guard`。

普通 im2col 描述符在最后一拍矩阵数据离开前端输出缓冲后发布 `conv_done_r`，释放其客户端在途状态。后台缓存填充和预取由 `rd_busy`、`conv_busy` 持续记录，相同图像配置的下一描述符可继续执行。切换至线性读取时，DMA 等待前端、输出缓冲和窗口队列空闲，并在图像任务中等待读保护器及 AXI 读复用器排空。

## 8. 同步窗口缓存

`conv_windowed_cache` 保存原始输入字节。顶层默认 `IM2COL_CACHE_BYTES=8192`、`CONV_LINE_BYTES=128`、`CONV_CACHE_WAYS=2`，组数由 `IM2COL_CACHE_BYTES / (CONV_CACHE_WAYS * CONV_LINE_BYTES)` 得到（默认 32 组）。缓存采用 1-bit PLRU 两路组相联替换（`WAYS=1` 时退化为直接映射），元数据包含 `valid_q[SETS][WAYS]`、`plru_q[SETS]` 与同步 regfile Tag RAM，新任务配置时单周期清零全部有效位。

`conv_sdp_ram` 的地址以 32 位字为单位，读写宽度独立设置。存储器分为多个 32 位同步 bank，读取按自然地址组选择相应的 bank，写入使用字节掩码。总数据位数始终为 `DEPTH*32`；扩大读口只改变 bank 的组织与结果选择。AXI32/64 可分别填充 32/64 位数据，缓存读口可提供 32、64 或 128 位原始字。同地址读写由缓存控制逻辑避免。

`axi_dual_block_dma` 实例化 `conv_im2col_frontend` 时固定设置 `REGISTER_DESCRIPTOR=1`、`REGISTER_ROW_ADDRESS=1`、`REGISTER_CACHE_REQUEST=1` 与 `CACHE_RESPONSE_DEPTH=2`，通过两级流水步进器（Stage 0 坐标生成与 1-tile 连续性预判、Stage 1 地址与跨字切分寄存级）和两项响应缓冲隔开命中判断与数据消费，缓存命中时维持每周期一拍的吞吐。随机坐标跳跃复用单个共享 Radix-4（2-bit/cycle）串行除模单元。

`conv_windowed_cache` 内置两项顺序预取（提前 +1/+2 缓存行），需求缺失命中在途预取时直接合并提升为需求响应（demand promotion）。填充范围由 `conv_axi_span_reader` 取缓存行与合法输入张量区间的交集，并按有效字节及 4 KiB 边界分段。缓存旁路改变读取方式，实例化的数据容量保持不变。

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
