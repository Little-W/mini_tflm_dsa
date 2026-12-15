# 硬件图像转列前端与缓存架构说明

`conv_im2col_frontend` 接收卷积配置与输入激活（IA）分块描述符，依据 NHWC 格式输入张量实时计算采样坐标与字节地址，并通过本地 SRAM 快速通路或 L1 组相联缓存读取样本，最终按矩阵行列顺序输出经过偏置校正的 16 位有符号整数。该模块通过 2 项移位输入队列、无除法坐标步进器、窄通道核宽打包单元以及 `timing_v5` 进位选择电路，在 125 MHz 工作频率下维持单拍每周期的输出吞吐，同时将前端寄存器到寄存器路径全部收敛至 12 级逻辑以内。

![conv_im2col_frontend 零气泡流水架构、本地 SRAM 快速通路与缓存分流结构](figures/im2col_frontend_arch_v2.png)

图源：[Draw.io 可编辑文件](figures/im2col_frontend_arch_v2.drawio)。

## 源码文件布局与职责划分

在本次重构中，旧版分散于 `conv_im2col_control.sv`、`conv_im2col_geometry.sv`、`conv_im2col_stream.sv`、`conv_im2col_descriptor.sv`、`conv_im2col_prefetch.sv` 与 `conv_im2col_request.sv` 中的组合与时序逻辑已收口至 `conv_im2col_frontend.sv`，原文件保留为空白占位桩以维持编译文件列表兼容。缓存引擎独立为 `conv_im2col_cache.sv`，串行除模与输出打包逻辑位于 `conv_im2col_common_ops.sv`，线性 DMA 读守卫位于 `conv_axi_read_guard.sv`。

| 源码文件 | 行数 | 模块职责 |
|---|---:|---|
| `rtl/npu/conv/im2col/conv_im2col_frontend.sv` | 2953 | 顶层接口、2 项移位分块输入队列、1-Tile 连续性快照、Stage 0 无除法坐标步进与核宽打包、0xF000_0000 本地 SRAM 直通读、Stage 1 寄存级与 8 项元数据 FIFO |
| `rtl/npu/conv/im2col/conv_im2col_cache.sv` | 731 | 专用于图像转列前端的 L1 组相联标签与数据缓存、1 位 PLRU 替换、2 项顺序预取与 `conv_axi_span_reader` 区间填充控制 |
| `rtl/npu/conv/im2col/conv_im2col_common_ops.sv` | 165 | 共享 Radix-4 串行无符号除模单元 `conv_serial_divmod` 与 Stage 2 纯组合对齐打包器 `conv_stream_formatter` |
| `rtl/npu/conv/im2col/conv_im2col_pkg.sv` | 26 | 单批次 NHWC 输入张量几何尺寸、通道分组、填充步长、数据类型与缓存控制结构体 `conv_cfg_t` |
| `rtl/npu/conv/axi_read/conv_axi_read_guard.sv` | 467 | 卷积线性读取路径的 4 区间越界保护、尾部补零、4 KiB 页边界检查与 `s_bypass_guard` 旁路控制 |
| `rtl/npu/conv/im2col/conv_im2col_control.sv`、`conv_im2col_geometry.sv`、`conv_im2col_stream.sv` | 各 6 | 重构后保留的文件列表兼容占位桩 |

父模块保留全部公开参数与既有握手端口协议。外部调度提示端口（`coord_hint_*`、`coord_final_*`、`coord_cancel_*`）与兼容参数（`REGISTER_DESCRIPTOR`、`REGISTER_ROW_ADDRESS`、`REGISTER_CACHE_REQUEST`、`CACHE_RESPONSE_DEPTH`）均保持接口兼容，提示端口的就绪信号恒置为高电平而不占用额外预测器面积。

## 零气泡流水发射与无除法坐标步进

前端在入口处设置 2 项移位寄存分块输入队列（`tq_head_q` 与 `tq_next_q`），其 `tile_ready` 信号仅由 `!tq_full && !cache_cfg_valid_q && cfg_valid_q && !error_q` 纯寄存驱动，隔离下游流式阶段与缓存的组合反压。分块描述符入队时，电路使用 8 位进位选择减法并行预计算 `cols_eff`、`active_cols`、`p_end_32`、`p_has_more`、`q_has_more`、`desc_ok_geom` 以及首两个核步进（`tap0`、`tap1`）的通道余量与字节偏移，避免在出队启动时串联宽位减法器。

主状态机包含 `ST_IDLE`、`ST_CFG1`、`ST_CFG4`、`ST_DIV_P`、`ST_DIV_Q1`、`ST_DIV_Q2`、`ST_INIT_A` 与 `ST_STREAM` 八个运行状态。在 `ST_CFG1` 阶段，前端利用单个 3 级流水 `32×17` 共享乘法器（`M0` 选通、`M1` 乘积寄存、`M2` 写回）在 14 个连续步骤内零气泡完成张量尺寸、归约长度 `red_len_q`、行字节跨度 `row_bytes_q`、输出换行字节增量 `ox_wrap_bytes_q`、核换行字节增量 `kx_wrap_bytes_q` 与基准填充地址 `base_pad_addr_q` 的预计算，流式执行阶段不再触发任何乘法运算。

为了在分块切换与行列推进期间避免除法延迟，前端维护两类可分离的 1-Tile 连续性快照寄存器：

| 维度 | 命中候选集合 | 命中判别与零气泡衔接机制 |
|---|---|---|
| 输出空间位置 `p` | `saved_p0`（当前起点）、`saved_pn`（上一分块末行之后位置）、`p_is_zero`（`p0=0`） | 使用 3 位分组平衡 LUT6 比较器将 `tq_head_q.p0` 与快照并行比对，无 MUXF7/MUXF8 级联 |
| 归约窗口位置 `q` | `saved_q0`、`saved_qn`（第 0 行末尾缓存的下一顺序 `q`）、`saved_qt1`（`+1×group_c`）、`saved_qt2`（`+2×group_c`）、`saved_qf`（当前像素首步进）、`saved_qrow`（行首 `ox=0` 首步进）、`q_is_tap0`、`q_is_tap1` | 在 `ST_STREAM` 阶段并行单周期预计算 `qt1` 与 `qt2`，覆盖标准卷积顺序遍历及深度可分离卷积跨核步进模式 |

当处于 `ST_STREAM` 的当前分块发射最后一拍（`s0_can_advance && s0_row_done && s0_tile_last`）且队头下一分块同时满足 `b2b_cfg_ok_k && hit_p_any && hit_q_any` 时，电路拉高 `tq_pop_b2b`，在同一时钟上升沿弹出新分块并直接装入 Stage 0 步进寄存器，下一周期无需返回 `ST_IDLE` 即可发射新分块首拍，实现分块间零气泡衔接。仅当出现随机跳跃且未命中上述快照时，状态机才回退至共享 Radix-4（每周期 2 位）串行除模单元 `conv_serial_divmod` 与 `ST_INIT_A` 共享乘法器恢复起始坐标。

在 Stage 0 步进内部，前端同时保存当前输入坐标（`cur_in_y_q`、`cur_in_x_q`）与剩余边界差值（`cur_y_rem_m1_q = input_h - 1 - in_y`、`cur_x_rem_m1_q = input_w - 1 - in_x`），空间越界判定 `s0_oob_coord` 直接由这四个有符号寄存器的最高符号位经单级 LUT4 逻辑或生成，取消运行期加减比较链。换行时通过 3:2 进位保留加法器同步计算下一行的 `nxt_row_in_x`、`nxt_row_in_y` 与剩余边界。

## 本地 SRAM 快速通路与 AXI 读守卫分流

前端在 `ST_CFG4` 配置提交周期内根据张量地址区间锁存 `sp_fast_en_q` 标志。当同时满足以下四项条件时，`sp_fast_en_q` 置为 1：

1. 片上共享本地 SRAM 有效容量 `i_sp_fast_bytes` 非零。
2. 输入张量基址高 16 位 `c_q.input_base[31:16]` 等于 `16'hF000`。
3. 张量总字节数 `cache_cfg_bytes_q` 小于 128 KiB（高位 `[31:17]` 全零）。
4. 起始偏移与总字节数之和 `c_q.input_base[15:0] + cache_cfg_bytes_q[16:0]` 不超过 `i_sp_fast_bytes[16:0]`。

当 `sp_fast_en_q = 1` 时，非补零拍在 Stage 0 直接计算 16 位低端地址 `sp_s0_addr16 = cur_p_addr_q[15:0] + cur_q_off_q[15:0]`（仅需 4 级 CARRY4），绕过 Stage 1 寄存级与 `u_cache`，以 128 位字地址 `o_sp_fast_rd_addr = {4'd0, sp_s0_addr16[15:4]}` 直接发起片上本地 SRAM 读请求，并同步将节拍元数据推入 8 项 `meta_fifo_q`。在 `npu_top` 顶层仲裁中，外部路由读端口 `i_sp_rd_en` 对本地 SRAM 享有严格优先权，前端仅在 `i_sp_fast_rd_gnt = !i_sp_rd_en` 为高时完成握手发射。本地 SRAM 返回的 128 位数据在 `R1` 级依据 `sp_r1_lane_q` 切分为 64 位或 32 位总线字，当 8 项响应队列 `sp_rsp_fifo_q` 为空且 Stage 2 可立即消费时直接旁路交付 `conv_stream_formatter`，消除额外排队周期。

当 `sp_fast_en_q = 0` 时，输入张量位于外部存储器空间，Stage 0 输出经 Stage 1 寄存级（`s1_*_q`）隔离后同时送入 `u_cache` 与 8 项 `meta_fifo_q`。在 `axi_dual_block_dma` 顶层集成结构中，两类 AXI4 读事务执行明确分流：

- **图像转列缓存读通道**：`conv_im2col_cache` 内部例化 `conv_axi_span_reader`，每次缺失填充均按张量合法边界 `[base_q, end_q)` 精确裁剪起始地址与字节数并自动拆分页边界，因此其 AXI4 读通道直接接入共享读仲裁器，不经过 `conv_axi_read_guard`。
- **线性 DMA 读通道与守卫旁路**：卷积权重、偏置、输出乘数与移位参数等线性读取请求先经过 `u_read_address_buffer`，再送入 `conv_axi_read_guard`。守卫模块配置 4 组允许访问的字节区间 `[cfg_base[0..3], cfg_end[0..3])`，并通过 `conv_guard_page_boundary` 并行检查 4 KiB 页边界。当上游拉高 `s_bypass_guard` 或整个突发完全落入任一合法分配区间且不跨 4 KiB 页时，守卫直接走 `FAST_AR -> FAST_R` 整段突发直通；当突发触及区间尾端或跨页时，守卫转入 `PREP -> WORD_AR -> WORD_R -> OUT`，按逐字或逐字节合法掩码读取并将越界尾部通道清零返回。

## C=1 与 C=3 通道下的核宽打包优化

在首层图像输入（`C=3`）或灰度特征图（`C=1`）卷积中，每个像素的通道数远小于总线单拍承载能力（64 位总线每拍可传 8 个 INT8 通道）。若按常规方式在单个卷积核列 `kx` 内按通道切分，每拍最多只能输出 1 个或 3 个有效通道，导致通道利用率偏低且节拍数翻倍。

当卷积配置满足 `!input_s16`（INT8）、`dilation_w == 1`、`1 < kernel_w <= 16` 且 `group_c == input_c == 1`（或 `3`）时，前端在 `ST_CFG4` 锁存 `pack_c1_en_q`（或 `pack_c3_en_q`）。由于 NHWC 布局下同一 `ky` 行内相邻 `kx` 像素在存储器中字节连续，Stage 0 利用单级 6 输入 LUT6 组合网络并行生成各通道的温度计掩码 `mask_val_k`：

- `m_act_max_k`：受当前分块剩余有效列数 `cur_cols_rem_act_q` 与窄模式上限约束。
- `m_cap_k`：受当前 64 位或 32 位总线字剩余字节数约束（由显式展开的 3 位偏移 `s0_byte_off` 决定）。
- `m_pack_k`：由当前核列剩余步数 `cur_kx_rem_m1_q`、输入行剩余有效像素 `cur_x_rem_m1_q` 与当前像素剩余通道 `cur_ch_rem_q[1:0]` 共同约束，确保打包不跨越 `ky` 核行边界且不将越界像素混入有效像素。

随后，电路直接从温度计码 `mask_val_k` 译码得到本拍合并列数 `step_val_k`、跨过的核列增量 `pack_dkx_k` 与下拍像素剩余通道 `pack_c3_nxt_ch_rem`。对于 `C=3` 模式，同 `ky` 行内像素基址的 `+3`、`+6`、`+9` 字节偏移与掩码生成完全并行计算，末端仅通过单级 4 选 1 LUT6 选出 `pack_c3_pix_off`；触发 `pack_ky_wrap` 换行时，电路采用 3:2 进位保留加法器并行完成 `pk_base + kx_wrap_bytes_q + kx_rem_bytes3` 的三操作数求和，直接定位到下一 `ky` 行的 `kx=0, ch=0` 字节位置。

## 时序收敛与寄存器面积瘦身

为在 125 MHz 频率下消除深层组合逻辑并压缩控制集与触发器面积，本版前端实施了 `timing_v5` 关键路径拆解与异步复位寄存器瘦身：

| 优化项目 | 优化前瓶颈 | 电路改造机制 | 量化结果 |
|---|---|---|---|
| 异步复位寄存器瘦身 | 前端含 3,137 个异步复位 FDCE 触发器，高扇出复位网络与多控制集加剧布线拥塞 | 将时序块拆分为双块：仅状态机、有效位、指针与计数器保留 `always_ff @(posedge clk or negedge rst_n)`；配置、坐标快照、Stage 1 载荷与 FIFO 数据阵列入队前必先写入，改用无异步复位 `always_ff @(posedge clk)` | FDCE 数量从 3,137 个削减至 65 个（降幅 98.5%） |
| Stage 0 步进进位选择 | `t_active_cols_q -> cur_q_off_q` 存在 23 级串行进位与选择器深路径 | 采用递减剩余计数与 5 位低位 + 14/13 位高位进位选择拆分；利用温度计码查表直接求 `dx`/`in_x`/`x_rem_m1` 高位进位与借位，切断 `step_val` 后串接 CARRY4 | 前端寄存器到寄存器路径全部收敛至 `<= 12` 级逻辑 |
| 启动坐标和与比较树 | 32 位连续性相等比较与 18/19 位起始坐标求和在综合后生成深层 MUXF7/MUXF8 与长 CARRY4 链 | 8 路 32 位相等比较显式拆为 3 位分组平衡 LUT6 规约；初始坐标和采用 `3+7+8` 与 `3+8+8` 进位选择拆分，每段不超过 2 级 CARRY4；`(* keep = "true" *)` 固定 6 输入 LUT6 边界 | 输入到寄存器 `<= 11` 级，寄存器到输出 `<= 8` 级，零额外周期开销 |
| 缓存查表与元数据解耦 | `conv_im2col_cache` 的 `valid_q`/`plru_q` 读写耦合与动态索引写入产生 20 至 22 级深路径 | 独立元数据读地址 `meta_rd_set`、显式定值地址译码写回、3 位分组平衡标签比较、并行 demand/prefetch 裁剪与 `req_ready` 代数化简 | 缓存路径与前端整体同步收敛，维持单拍命中吞吐 |

## L1 组相联标签与数据缓存机制

`conv_im2col_cache` 面向外部存储器读取提供参数化 2 路组相联 L1 缓存（默认 `SETS=128`、`WAYS=2`、`LINE_BYTES=16`，亦支持 `WAYS=1` 退化为直接映射），其内部结构如下图所示。

![conv_im2col_cache L1 组相联标签与数据缓存微架构及替换机制](figures/im2col_cache_l1_pipeline.png)

图源：[Draw.io 可编辑文件](figures/im2col_cache_l1_pipeline.drawio)。

缓存将 32 位字节地址划分为标签 `l1_tag = addr[31 -: TAG_W]`（默认 21 位）、组索引 `l1_set = addr[LB +: SW]`（默认 7 位）与行内字索引 `word_idx`。每一路包含同步读 `regfile` 实现的 `u_tag_ram` 与 `conv_sdp_ram` 实现的 `u_data_ram`，有效位 `valid_q[SETS][WAYS]` 与 1 位伪最近最少使用替换位 `plru_q[SETS]` 单独保存于寄存器阵列中。

- **命中判别**：需求请求在 `ram_rd_en_demand` 周期同步读取两路标签、两路数据及当前组的 `valid_q`、`plru_q`。下一周期 L1 级采用每组不超过 3 位的平衡分组比较器 `g_hit_cmp` 生成 `l1_eq_lo[w]` 与 `l1_eq_hi[w]`，进而得到 `l1_way_hit[1:0]`。当地址位于合法范围 `[base_q, end_q)`、未开启旁路且任一路命中时，`l1_hit` 置高，在出口寄存器空闲或下游就绪时直接装入 `rsp_data_q` 并将该组的 `plru_q[l1_set]` 更新为 `~l1_hit_way[0]`。
- **替换与缺失填充**：未命中且填充引擎空闲时，电路按优先空路原则选择替换路（`!l1_valid_ways_q[0]` 选 Way 0，`!l1_valid_ways_q[1]` 选 Way 1，双路均有效时选 `l1_plru_q`），并由并行预计算好的边界裁剪单元送出 `fill_req_addr_q` 与 `fill_req_bytes_q`，状态机经 `FILL_REQ -> FILL_DATA` 调用 `conv_axi_span_reader` 完成 AXI4 突发读取。返回节拍按 `span_rsp_strb` 写入目标路 `u_data_ram`，同时通过 `fill_beat_matches_demand` 截获需求字至 `fill_demand_word_q`；末拍到达时同步写回 `u_tag_ram`、`valid_q` 与 `plru_q`，并经 `fill_retire_direct` 直接向出口交付数据，免除额外重读周期。
- **顺序预取与在途提升**：需求未命中或命中上一次预取行 `pf_last_line_q` 时，若配置期预计算好的 `end_m_1line_q` / `end_m_2line_q` 判定后续第 1、第 2 缓存行未越界，缓存将其压入 2 项预取队列 `pf_valid_q[1:0]`，在空闲周期发起标签探测 `pf_probe_q` 与后台填充。若需求请求恰好命中正在后台填充的预取行（`fill_line_eq_l1`），电路触发 `l1_promote_pf` 将其提升为需求服务，并在填充完成后执行 1 周期 `fill_replay_rd_q` 重读交付。

## 数值推导：C=3 3×3 核宽打包与 0xF000_0000 直通访存

以下通过一组完整卷积参数推导 `pack_c3_en_q=1` 与 `sp_fast_en_q=1` 联合工作时的逐拍状态转移与存储地址映射。

![C=3、3×3 卷积核的核宽（kx）打包与 0xF000_0000 本地 SRAM 直通访存数值推导](figures/im2col_c3_kx_packing_walkthrough.png)

图源：[Draw.io 可编辑文件](figures/im2col_c3_kx_packing_walkthrough.drawio)。

**配置与预计算参数**：设输入张量为 `5×5×3` 的 INT8 数据（`input_h=5`、`input_w=5`、`input_c=group_c=3`、`group_offset=0`、`input_s16=0`、`input_offset=0`），卷积核为 `3×3`（`kernel_h=kernel_w=3`、`stride_h=stride_w=1`、`dilation_h=dilation_w=1`、`pad_top=pad_left=1`），输出尺寸为 `5×5`，`input_base = 0xF000_0000`，片上本地 SRAM 有效容量 `i_sp_fast_bytes = 65536` 字节，前端实例参数为 `SIZE=16`、`BUS_WIDTH=64`（`BUS_BYTES=8`、`OFF_W=3`）、`LANES=8`。

在 `ST_CFG1` 与 `ST_CFG4` 完成后，配置寄存器锁存以下定值：

- `row_bytes_q = 5 × 3 = 15` 字节（`0x0F`），`dil_x_bytes_q = 3`，`dil_y_bytes_q = 15`，`kx_wrap_bytes_q = 15 - (3 - 1) × 3 = 9` 字节（`0x09`）。
- `red_len_q = 3 × 3 × 3 = 27`，`cache_cfg_bytes_q = 5 × 5 × 3 = 75` 字节（`0x4B`）。
- `base_pad_addr_q = 0xF000_0000 - 15 - 3 = 0xEFFF_FFEE`（32 位无符号模算术）。
- 地址区间检查 `0x0000 + 75 <= 65536` 成立，锁存 `sp_fast_en_q = 1`；通道与核宽条件全部满足，锁存 `pack_c3_en_q = 1`。

**逐拍发射推导**：取输出空间点 `p = 6`（对应 `oy=1, ox=1`），输入分块描述符为 `tile_p0=6`、`tile_q0=0`、`tile_rows=1`、`tile_cols=16`。由于 `red_len_q - 0 = 27 >= 16`，有效列数 `t_active_cols_q = 16`。起点状态为 `cur_iy_q=0`、`cur_ix_q=0`、`cur_p_addr_q = 0xEFFF_FFEE + 15 + 3 = 0xF000_0000`，`cur_ky_q=0`、`cur_kx_q=0`、`cur_ch_rem_q=3`、`cur_kx_rem_m1_q=2`、`cur_q_off_q=0`、`cur_q_pix_off_q=0`。

| 发射拍 | 覆盖归约列 `q` | `sp_s0_addr16` 与 SRAM 读字 | `s0_byte_off` | `mask_val_k` 与 `step_val_k` | `pack_dkx_k` 与状态更新结果 |
|---:|---|---|---|---|---|
| Beat 0 | `0..7`（`ky=0, kx=0..2`） | `0x0000` -> 字 `16'h0000`，低 64 位（`lane=0`） | `0` | `8'hFF`（8 通道） | `pack_dkx_k=2`、`pack_c3_nxt_ch_rem=1`、`pack_ky_wrap=0`；`cur_kx_q -> 2`，`cur_q_pix_off_q -> 0x06`（`pix_p6`），`cur_q_off_q -> 0x08` |
| Beat 1 | `8`（`ky=0, kx=2, ch=2`） | `0x0008` -> 字 `16'h0000`，高 64 位（`lane=1`） | `0` | `8'h01`（1 通道） | `cur_kx_last_q=1` 且 `ch_rem=1` 触发 `pack_ky_wrap=1`；3:2 CSA 换行 `0x06 + 9 + 0 = 0x0F`；`cur_ky_q -> 1, cur_kx_q -> 0, cur_ch_rem_q -> 3` |
| Beat 2 | `9`（`ky=1, kx=0, ch=0`） | `0x000F` -> 字 `16'h0000`，高 64 位（`lane=1`） | `7` | `8'h01`（受 `m_cap_k` 64 位字尾截断） | `pack_dkx_k=0`、`pack_c3_nxt_ch_rem=2`；`cur_kx_q` 保持 0，`cur_q_pix_off_q` 保持 `0x0F`，`cur_q_off_q -> 0x10` |
| Beat 3 | `10..15`（`ky=1, kx=0..2`） | `0x0010` -> 字 `16'h0001`，低 64 位（`lane=0`） | `0` | `8'h3F`（6 通道，剩余有效列截断） | `pack_dkx_k=2`，`s0_row_done=1`、`s0_tile_last=1`；将 `q=16`（`ky=1, kx=2, ch_rem=2`）写入 `saved_qn` 供下一分块零气泡衔接 |

上述 16 列数据在启用 `C=3` 核宽打包后仅需 4 拍（`8 + 1 + 1 + 6`）完成发射；若未启用核宽打包，每个 `kx` 像素最多输出 3 通道且在 64 位字边界再次拆分，需要 7 至 8 拍才能完成。同时，由于 `sp_fast_en_q=1`，全部 4 拍均由 Stage 0 直接驱动 128 位片上本地 SRAM 读口并在 1 拍后经 `R1/R2` 交付 Stage 2 打包输出，未触发任何缓存缺失填充周期。
