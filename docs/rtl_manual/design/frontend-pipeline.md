# 卷积图像转列前端流水线与双通路访存时序设计

[设计解读索引](README.md) · [上一篇：窗口缓存与复用](window-cache-reuse.md)

## 1. 设计范围与顶层集成配置

本专题说明重构后的卷积图像转列前端如何在单时钟域内实现分块零气泡衔接、无除法坐标步进、本地 SRAM 快速通路与 L1 组相联缓存双路径访存，以及 Stage 2 元数据对齐交付。全部寄存状态在 `clk` 上升沿更新，组合条件在上升沿之前稳定完成。

本专题对照的真实源码包括：

- [conv_im2col_frontend.sv](../../../rtl/npu/conv/im2col/conv_im2col_frontend.sv)：前端顶层流水、2 项移位输入队列、连续性快照、Stage 0 步进与核宽打包、本地 SRAM 直通读通道与 8 项元数据 FIFO。
- [conv_im2col_cache.sv](../../../rtl/npu/conv/im2col/conv_im2col_cache.sv)：L1 2 路组相联标签与数据缓存、1 位 PLRU 替换、2 项顺序预取与缺失填充引擎。
- [conv_im2col_common_ops.sv](../../../rtl/npu/conv/im2col/conv_im2col_common_ops.sv)：Radix-4 串行除模单元 `conv_serial_divmod` 与 Stage 2 对齐打包器 `conv_stream_formatter`。
- [conv_axi_read_guard.sv](../../../rtl/npu/conv/axi_read/conv_axi_read_guard.sv)：线性 DMA 读路径的 4 区间越界保护、4 KiB 页边界检查与旁路控制。
- [axi_dual_block_dma.sv](../../../rtl/npu/dma/block/axi_dual_block_dma.sv) 与 [npu_top.sv](../../../rtl/npu/top/npu_top.sv)：前端例化、本地 SRAM 端口仲裁与 AXI4 读分流集成。

旧版的 `conv_im2col_control.sv`、`conv_im2col_geometry.sv`、`conv_im2col_stream.sv`、`conv_im2col_descriptor.sv`、`conv_im2col_prefetch.sv` 与 `conv_im2col_request.sv` 已收口为兼容占位桩，不再承载运行逻辑。在 `axi_dual_block_dma.sv` 的顶层集成中，前端保留兼容参数（`REGISTER_DESCRIPTOR=1`、`REGISTER_ROW_ADDRESS=1`、`REGISTER_CACHE_REQUEST=1`、`CACHE_RESPONSE_DEPTH=2`），实际流水边界由前端内部的 2 项移位输入队列、Stage 0/1/2 三级结构与 8 项元数据 FIFO（`META_DEPTH=8`）统一决定。

![conv_im2col_frontend 零气泡流水架构、本地 SRAM 快速通路与缓存分流结构](../../figures/im2col_frontend_arch_v2.png)

## 2. 2 项移位输入队列与零气泡背靠背发射

### 2.1 入队边界预计算与纯寄存反压

前端入口采用 2 项移位寄存队列（`tq_head_q` 与 `tq_next_q`）缓存分块描述符，不使用读指针多路选择器，从而切断指针译码串入 32 位相等比较器。`tile_ready` 仅依赖寄存状态：

```text
tile_ready = !tq_full && !cache_cfg_valid_q && cfg_valid_q && !error_q
```

当 `tile_valid && tile_ready` 成立时，组合逻辑使用 8 位进位选择减法并行完成 `red_len_q - tile_q0` 与 `pos_count_q - tile_p0` 的边界计算，在写入 `tq_head_q` 或 `tq_next_q` 前即生成 `cols_eff`、`active_cols`、`p_end_32`、`p_has_more`、`q_has_more`、`desc_ok_geom` 以及 `p_is_zero`、`q_is_tap0`、`q_is_tap1` 与 `tap01_off`。

### 2.2 1-Tile 连续性快照与背靠背出队

前端在运行期间维护多组坐标与地址快照，覆盖标准卷积顺序分块与深度可分离卷积跨核步进模式：

- **输出空间维度 `p`**：比较 `tq_head_q.p0` 是否命中 `saved_p0`（重复 `p0`）、`saved_pn`（上一分块末行之后保存的顺序下一 `p`）或 `p_is_zero`（`p0 = 0`）。
- **归约窗口维度 `q`**：比较 `tq_head_q.q0` 是否命中 `saved_q0`（重复 `q0`）、`saved_qn`（第 0 行末尾缓存的顺序下一 `q`）、`saved_qt1` / `saved_qt2`（`ST_STREAM` 单周期并行预计算的 `+1×group_c` 与 `+2×group_c` 跨核步进）、`saved_qf`（当前像素首步进）、`saved_qrow`（行首 `ox = 0` 首步进）、`q_is_tap0`（`q0 < group_c`）或 `q_is_tap1`（`group_c <= q0 < 2×group_c`）。

8 路 32 位相等比较均以 3 位分组平衡 LUT6 树实现（`g_hit_eq32`），零 MUXF7/MUXF8 级联。当当前分块在 `ST_STREAM` 发射最后一拍（`s0_can_advance && s0_row_done && s0_tile_last`）且队头下一分块满足 `b2b_hit_ok = b2b_cfg_ok_k && hit_p_any && hit_q_any` 时，`tq_pop_b2b` 拉高，前端在同一时钟上升沿弹出新分块并利用 `3+7+8` 与 `3+8+8` 进位选择加法器装入初始 `(cur_in_y_q, cur_in_x_q, cur_y_rem_m1_q, cur_x_rem_m1_q)`，下一周期不经 `ST_IDLE` 直接发射新分块首拍。

仅当发生非顺序随机跳跃导致 `hit_p_any` 或 `hit_q_any` 为零时，状态机才经 `ST_IDLE` 启动共享 Radix-4 串行除模单元 `conv_serial_divmod`（`ST_DIV_P -> ST_DIV_Q1 -> ST_DIV_Q2`）与共享 3 级流水 `32×17` 乘法器（`ST_INIT_A`）重建初始坐标。

## 3. 零气泡背靠背发射与本地 SRAM 快速通路时序

当配置阶段的 `ST_CFG4` 检测到输入张量完全位于 `0xF000_0000` 本地 SRAM 空间（`i_sp_fast_bytes != 0`、`input_base[31:16] == 16'hF000` 且 `input_base[15:0] + cache_cfg_bytes_q <= i_sp_fast_bytes`）时，`sp_fast_en_q` 置为 1。此时非补零拍在 Stage 0 直接计算 16 位低端地址 `sp_s0_addr16 = cur_p_addr_q[15:0] + cur_q_off_q[15:0]`，以 128 位字地址 `o_sp_fast_rd_addr = {4'd0, sp_s0_addr16[15:4]}` 驱动本地 SRAM 读端口，跳过 Stage 1 与 `u_cache`，并同步向 8 项 `meta_fifo_q` 推入节拍元数据。

在 `npu_top.sv` 中，外部路由读端口 `i_sp_rd_en` 对共享本地 SRAM 享有严格优先权，前端的授权信号定义为 `i_sp_fast_rd_gnt = !i_sp_rd_en`。授权有效时，Stage 0 每拍推进一次读发射，片上同步 SRAM 在下一周期（`R1` 级）返回 128 位数据并按 `sp_r1_lane_q` 选取 64 位或 32 位总线字。当 8 项响应队列 `sp_rsp_fifo_q` 为空且下游 `wr_ready = 1` 时，`R1` 数据直接旁路进入 `conv_stream_formatter`，整个通路从地址发射到 `wr_valid` 输出仅需 1 个时钟周期。

![零气泡背靠背分块衔接与本地 SRAM 直通读流水时序](../figures/design/frontend-overlap.png)

图源：[WaveDrom 时序源](../figures/design/frontend-overlap.json5) · [SVG 矢量图](../figures/design/frontend-overlap.svg)。

| 周期 | 边沿采样条件 | 边沿后流水动作 |
|---:|---|---|
| 0 | `st_q = ST_STREAM`（分块 `T0`），`o_sp_fast_rd_en = 1`，`i_sp_fast_rd_gnt = 1` | 发射 `T0` 倒数第 2 拍地址 `T0_n-1`，同步压入 `meta_fifo_q` |
| 1 | `s0_tile_last = 1`，队头 `T1` 命中连续性快照使 `tq_pop_b2b = 1` | 发射 `T0_last` 的同时弹出 `T1` 并重装 Stage 0 坐标；同期 `R1` 交付 `T0_n-1`，`wr_valid = 1` |
| 2 | `st_q` 保持 `ST_STREAM`（已切换为 `T1`），零空闲气泡 | 立即发射 `T1` 首拍地址 `T1_0`；同期 `R1` 交付 `T0_last` 且 `wr_last = 1` |
| 3 | `T0_last` 已在周期 2 末完成 `wr_valid && wr_ready` 握手 | 拉高单周期 `tile_done` 回报 `T0` 完成；同期继续发射 `T1_1` 并交付 `T1_0` |

若在任意周期外部路由占用本地 SRAM 导致 `i_sp_fast_rd_gnt = 0`，`s0_can_advance` 对非补零拍拉低，Stage 0 保持当前坐标与地址等待下一周期授权，已发射并进入 `R1` 或 `sp_rsp_fifo_q` 的在途数据不受影响。若下游 `wr_ready = 0`，`R1` 返回数据自动压入 8 项 `sp_rsp_fifo_q` 缓冲，直至 `meta_full_q` 置高才反压 Stage 0 暂停发射。

## 4. Stage 0 无除法步进与 C=1/C=3 核宽打包机理

Stage 0 步进器不执行任何除法或乘法运算，而是维护递减剩余计数（`cur_cols_rem_tile_q`、`cur_cols_rem_act_q`、`cur_ch_rem_q`）与有符号边界余量（`cur_y_rem_m1_q`、`cur_x_rem_m1_q`）。空间越界信号 `s0_oob_coord` 仅由 4 个寄存器的符号位逻辑或构成，单级 LUT4 即可完成判别。

针对 `C = 1` 与 `C = 3` 的 INT8 非膨胀卷积（`pack_c1_en_q` / `pack_c3_en_q`），前端在单个 `ky` 核行内跨相邻 `kx` 像素连续打包最多 8 个有效通道：

1. **单级 LUT6 温度计掩码生成**：`g_mask_val_lut6` 并行计算分块有效列掩码 `m_act_max_k`、总线字容量掩码 `m_cap_k` 以及核宽与图像右边界掩码 `m_pack_k`，三者相与得到单调温度计码 `mask_val_k`。
2. **并行步长与核列增量译码**：直接从 `mask_val_k` 译出本拍输出列数 `step_val_k`、核列步进 `pack_dkx_k` 与下拍像素剩余通道 `pack_c3_nxt_ch_rem`。
3. **温度计码查表进位与并行像素偏移**：通过 `pack_dkx_therm_w` 直接查表生成 `dx`、`in_x`、`x_rem_m1` 的高位进位/借位，避免将 `step_val_k` 串入多级 CARRY4；`C = 3` 同 `ky` 行像素基址的 `+3`、`+6`、`+9` 偏移与掩码生成全并行计算，换行地址则通过 3:2 进位保留加法器单拍求得。

完整的 `5×5×3` INT8、`3×3` 卷积核在 `0xF000_0000` 本地 SRAM 下的 4 拍（`8 + 1 + 1 + 6`）数值推导见下图。

![C=3、3×3 卷积核的核宽（kx）打包与 0xF000_0000 本地 SRAM 直通访存数值推导](../../figures/im2col_c3_kx_packing_walkthrough.png)

## 5. L1 组相联缓存查表、缺失填充直退与预取提升

当输入张量位于外部存储器（`sp_fast_en_q = 0`）时，Stage 0 先将结果寄存至 Stage 1（`s1_*_q`）以切断步进到查表的组合路径，随后 Stage 1 在 `s1_can_issue` 成立时向 `conv_im2col_cache` 发射总线字对齐地址 `cache_req_addr`，并同步压入 `meta_fifo_q`。

![conv_im2col_cache L1 组相联标签与数据缓存微架构及替换机制](../../figures/im2col_cache_l1_pipeline.png)

### 5.1 命中、缺失直退与恢复接收时序

`conv_im2col_cache` 采用 1 级同步读（L0 发射 -> L1 查表）与 1 级解耦出口寄存器（`rsp_valid_q` / `rsp_data_q`）。在 L0 阶段，`req_ready` 经过代数等价化简，仅依赖 `fill_replay_rd_q`、需求填充状态、`FILL_DATA` 数据返回状态及 L1 命中可退条件，完全移除 `fill_line_eq_l1` 与 `fill_retire_direct` 的组合依赖。

![conv_im2col_cache L1 命中单拍流水、缺失填充直退与后续命中时序](../figures/design/im2col-cache-hit-miss.png)

图源：[WaveDrom 时序源](../figures/design/im2col-cache-hit-miss.json5) · [SVG 矢量图](../figures/design/im2col-cache-hit-miss.svg)。

| 周期 | 缓存内部状态与关键事件 | 接口表现 |
|---:|---|---|
| 0 | `req_valid = 1`、`req_ready = 1`，接收请求 A 并同步读取两路 `u_tag_ram`、`u_data_ram` 与 `meta_rd_set` | L0 接收 A |
| 1 | A 进入 L1，3 位分组比较器判定 `l1_hit = 1` 且出口空闲；同期 L0 接收请求 B | A 命中待装入出口，B 启动同步读 |
| 2 | A 装入 `rsp_data_q` 输出；B 在 L1 判定 `l1_miss = 1`，按 PLRU 选定替换路并进入 `FILL_REQ`，拉低 `req_ready` | 交付 `Data A`，L0 暂停接收 C |
| 3 | `u_span` 接收填充请求进入 `FILL_DATA`，返回数据写入 `u_data_ram` 并截获匹配字至 `fill_demand_word_q` | 外部 AXI4 突发填充进行中 |
| 4 | 末拍到达触发 `fill_complete` 与 `fill_retire_direct = 1`，同步写回 `u_tag_ram`、`valid_q` 与 `plru_q` | 末拍数据直接装入 `rsp_data_q`，无需重读 |
| 5 | 出口交付 `Data B`，`fill_st_q` 回到 `FILL_IDLE` 且 `l1_valid_q` 清零，`req_ready` 恢复为 1 并接收等待中的 C | 交付 `Data B`，L0 恢复接收 C |
| 6 | C 在 L1 命中并在周期 7 交付 `Data C` | 恢复单拍每周期命中吞吐 |

### 5.2 顺序预取与在途预取提升

配置接收时，缓存预先寄存 `end_m_1line_q = end_q - LINE_BYTES` 与 `end_m_2line_q = end_q - 2 × LINE_BYTES`，消除预取越界检查中的加法后比较路径。需求未命中或命中上一次预取行 `pf_last_line_q` 时，合法的后续 `+1`、`+2` 缓存行地址入队至 `pf_valid_q[1:0]`。当缓存无在途需求且空闲时，`pf_probe_fire` 发起标签探测；未命中则启动后台预取填充（`fill_for_demand_q = 0`、`fill_started_demand_q = 0`）。

若后台预取填充进行期间，新到达的 L1 需求缺失恰好与正在填充的行地址相同（4 位分组比较器 `fill_line_eq_l1 = 1`），电路拉高 `l1_promote_pf` 将 `fill_for_demand_q` 置 1，等待当前填充完成后置位 `fill_need_replay` 与 `fill_replay_rd_q`，在下一周期经解耦读口 `meta_rd_set = l1_set` 重读已写入的 `u_data_ram` 并正常命中交付，既避免重复发起外部 AXI4 突发，也防止漏采已返回的早拍字节。

## 6. DMA 顶层 AXI4 读分流与守卫协同

在 `axi_dual_block_dma.sv` 中，图像转列输入读取与卷积参数线性读取走两条分离的 AXI4 读前级通路，随后汇入共享读仲裁器：

1. **图像转列缓存通路**：`conv_im2col_cache` 在填充启动前并行计算需求与预取两路边界裁剪（`l1_clip_start_c` / `l1_clip_bytes_c` 与 `pf_clip_start_c` / `pf_clip_bytes_c`），保证送入 `conv_axi_span_reader` 的字节区间严格落于 `[base_q, end_q)` 且单次不超过 `LINE_BYTES`，`conv_axi_span_reader` 再负责 4 KiB 页边界拆分与首尾非对齐字节选通，因此该通路直接连接共享读仲裁器。
2. **线性 DMA 读守卫通路**：权重、偏置、乘数与移位参数等线性读取先经 `u_read_address_buffer` 寄存，再进入 `conv_axi_read_guard`。守卫模块通过 `conv_guard_page_boundary` 以 4 组 2 位并行进位逻辑检查 4 KiB 跨页条件，并与 4 组配置区间 `[cfg_base[i], cfg_end[i])` 并行比对。当 `s_bypass_guard = 1`、守卫未使能或整个突发完全落于合法区间且不跨页时，`fast_legal = 1`，守卫直接经 `FAST_AR -> FAST_R` 整段转发；否则进入 `PREP -> WORD_AR -> WORD_R -> OUT`，仅对区间内有效字节发起单字或单字节读取，越界尾部字节自动补零返回，并在 `PREP` 拍预寄存 `word_addr_upper_next_q` 以切断 32 位地址加一进位链。

## 7. 时序收敛与面积瘦身工程核验清单

核查或修改前端流水与缓存时序时，应依次对照以下七项约束：

1. **异步复位边界**：确认 `conv_im2col_frontend.sv` 中异步复位 `always_ff @(posedge clk or negedge rst_n)` 仅包含 65 个控制状态、有效位、指针与计数器寄存器，数据载荷与 FIFO 阵列保持无异步复位块，维持 FDCE 瘦身收益（3,137 -> 65，-98.5%）。
2. **关键路径级数**：确认 Stage 0 的 `q` 偏移 5 位/27 位进位选择、初始坐标 `3+7+8` / `3+8+8` 进位选择、温度计码查表进位以及 `(* keep = "true" *)` 6 输入 LUT6 隔离边界未被破坏，保证寄存器到寄存器路径全部收敛至 12 级以内。
3. **零气泡衔接条件**：核对 `tq_pop_b2b` 触发拍与 `s0_tile_last`、`b2b_hit_ok` 的同步关系，确认下一分块坐标重装不覆盖当前拍送入 Stage 1 或 `meta_fifo_q` 的元数据。
4. **本地 SRAM 仲裁与旁路**：核对 `sp_fast_en_q` 地址判别边界（`0xF000_0000` 及 `i_sp_fast_bytes`）、`i_sp_fast_rd_gnt` 停顿保持逻辑以及 `sp_rsp_fifo_q` 空队列直通旁路条件。
5. **C=1/C=3 核宽打包边界**：核对 `m_c1_kx_k` / `m_c3_kx_k` 与 `m_cap_k` 的截断优先级，确保不跨 `ky` 行、不越图像右边界且 `pack_ky_wrap` 换行地址与 `3:2 CSA` 运算一致。
6. **L1 缓存元数据解耦**：核对 `meta_rd_set` 读口、定值地址译码写回循环与 `req_ready_base` 代数化简条件，防止 `fill_line_eq_l1` 重新串入 `req_ready`。
7. **错误响应排空**：核对 `out_err_seen` 捕获 AXI4 读错误后，`stream_err_q` 拉高并保持 `cache_rsp_ready` 对在途响应排空，同时屏蔽后续 `wr_valid` 输出。
