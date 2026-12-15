# 统一共享静态随机存取存储器的物理映射与路由机制

神经网络处理器（NPU）片上不再设置独立的片上共享暂存区（Scratchpad）物理存储阵列，而是将全部 64 KiB 片上数据存储统一组织为 8 个 8 KiB 物理存储体（每个存储体宽 128 位、深 512 行），在输入激活（IA）、部分和（PS）与片上共享暂存区三类用途之间按存储体粒度动态共享。底层物理存储阵列在 [`ia_ps_channel_ram.sv`](../rtl/npu/buffers/ia_ps_channel_ram.sv)（固定四通道实现，默认启用）与 [`ia_ps_shared_ram.sv`](../rtl/npu/buffers/ia_ps_shared_ram.sv)（轮转共享实现）中提供两种 RTL 实现，顶层配合 [`npu_local_sram_router.sv`](../rtl/axi_top/npu_local_sram_router.sv) 完成 `0xF000_0000` 本地地址窗的 AXI4 拦截与 64 位至 128 位位宽桥接。

## 三路统一存储池与动态边界划分

在默认 64 KiB（8 × 8 KiB 存储体）配置下，物理存储体编号为 Bank 0 至 Bank 7。系统在任务配置阶段按存储体边界实施严格互斥划分，确保输入激活、部分和与跨层暂存区之间不发生跨用途端口争用：

1. **底部输入激活区（Bank 0 至 `ia_layout_banks - 1`）**：Bank 0 始终归属输入激活，宽度为 128 位并支持 16 位逐字节写掩码；当 `ia_ps_channel_ram` 处于 `p_bank_bytes >= 8192` 且仅分配 1 个输入激活存储体的配置时，Bank 0 内部按行号最低位拆分为奇偶两个 128 位 × 256 行子存储体（`g_bank0_split`），使两个输入激活端口在访问不同奇偶行时能够并发执行。软件在任务启动前可为输入激活分配 1、2 或 4 个存储体（总存储体数达到 8 且扣除顶部暂存区后满足约束时允许 4 块），多块配置下采用低位交织映射。
2. **中部部分和区（Bank `ia_layout_banks` 至 `p_banks - 1 - cfg_scratch_banks`）**：扣除底部输入激活区与顶部跨层暂存区后的剩余物理存储体全部划归部分和存储。在固定通道实现中，除 Bank 0 外的每个物理存储体进一步切分为 4 个 128 位 × `p_chunk_rows` 并行段（8 KiB 存储体对应 4 × 128 行），直接支撑 512 位宽部分和行单周期并行读写；在轮转实现中，部分和按高位相对块号顺序映射至对应物理存储体。
3. **顶部跨层暂存区（Bank `p_banks - cfg_scratch_banks` 至 `p_banks - 1`）**：跨层暂存区采用**自顶向下映射**规则，逻辑相对块号 `sp_rel_bank = 0` 映射至最高编号物理块 `p_banks - 1`（8 块配置下为 Bank 7），`sp_rel_bank = 1` 映射至 Bank 6。一般地，物理块 `sb`（`1 <= sb < p_banks`）归属暂存区的条件为 `(p_banks - 1 - sb) < cfg_scratch_banks`，且 Bank 0 恒不划入暂存区。

自顶向下映射使跨层暂存区的低偏移地址区间固定驻留在高编号物理存储体中。当神经网络推理进入中后段通道数增大的卷积层时，软件通过寄存器将 `cfg_scratch_banks` 由 6 调降至 4，位于低地址 32 KiB 区间 `[0xF000_0000, 0xF000_8000)` 内的活跃特征图继续保持在 Bank 7 至 Bank 4，无需片上数据搬移，而被释放的 Bank 2 与 Bank 3 立即并入底部共享池（例如并入部分和区使部分和容量从 8 KiB 扩展至 24 KiB，或按需为输入激活与部分和各分配 2 块）。

![统一 64 KiB SRAM 8-Bank 交叉开关与三路并发微架构](figures/unified_sram_bank_crossbar_detail.png)

### 动态边界控制寄存器与物理交叉开关译码机制

软件通过 [`npu_axil_reg_if.sv`](../rtl/axi_top/npu_axil_reg_if.sv) 中的 AXI-Lite 控制寄存器组动态调整顶部跨层暂存区与底部输入激活/部分和区之间的物理边界：

| 寄存器名 | 字节偏移 | 访问属性 | 功能说明 |
| --- | --- | --- | --- |
| `REG_SHARED_TOTAL_BYTES` | `0x100` | 只读 | 扣除顶部暂存区后可供输入激活与部分和使用的有效共享总字节容量（`SHARED_TOTAL_BYTES - shared_scratch_bytes`，`scratch_banks = 0` 时为 65536） |
| `REG_SHARED_BANK_BYTES` | `0x104` | 只读 | 单个物理存储体字节容量（FPGA 与统一 64 KiB 配置为 8192） |
| `REG_SHARED_IA_BANKS` | `0x108` | 读/写 | 当前分配给输入激活区的物理存储体数量（合法值 1、2 或 4） |
| `REG_SHARED_IA_BANK_MASK` | `0x10c` | 只读 | 在当前 `REG_SHARED_SCRATCH_BANKS` 约束下允许配置的输入激活块数位掩码 |
| `REG_SHARED_SCRATCH_BANKS` | `0x118` | 读/写 | 分配给顶部跨层暂存区的物理存储体数量（合法值 `0..6`），对应 C 宏 `NPU_REG_SHARED_SCRATCH_BANKS` |
| `REG_SHARED_SCRATCH_BYTES` | `0x11c` | 只读 | 当前生效的跨层暂存区字节容量（`cfg_shared_scratch_banks_q * SHARED_BANK_BYTES`） |
| `REG_PS_POOL_BYTES` | `0x134` | 只读 | 扣除顶部暂存区与输入激活区后当前可供部分和使用的字节容量 |
| `REG_IA_CACHE_BYTES` | `0x138` | 只读 | 当前分配给输入激活区的字节容量（`cfg_shared_ia_banks_q * SHARED_BANK_BYTES`） |

在 `npu_axil_reg_if.sv` 中，硬件对 `0x118`（`REG_SHARED_SCRATCH_BANKS`）与 `0x108`（`REG_SHARED_IA_BANKS`）的写入实施严格合法性校验：

- **配额上限与错误应答**：扣除顶部暂存区后的可用存储体数 `avail_banks = p_banks - cfg_scratch_banks` 必须满足 `cfg_ia_banks + cfg_scratch_banks + SHARED_MIN_PS_BANKS <= p_banks`（固定四通道模式下 `SHARED_MIN_PS_BANKS = 1`，轮转模式下为 4）。在 8 × 8 KiB 配置下，`0x118` 的合法取值范围为 `0..6`（对应 0 至 48 KiB 暂存区容量），复位时按 `LOCAL_SRAM_RST_BANKS` 初始化（默认 6 块 48 KiB 暂存区，保留 1 块输入激活与 1 块部分和）。若在 NPU 忙（`npu_busy_q || i_cmd_busy`）期间写入，或写入值超出上限，接口返回 AXI-Lite `SLVERR`（`2'b10`）并保持原配置不变。
- **自动回退联动**：当软件增大 `0x118` 且新值与当前 `cfg_shared_ia_banks_q` 之和超出 `p_banks - SHARED_MIN_PS_BANKS` 时，硬件在同一写周期内自动将 `cfg_shared_ia_banks_q` 回退为 `1`，避免出现短暂的非法边界态。在硬件命令流模式下，驱动通过 `WAIT_IDLE` 指令等待前一层流水排空后顺序写入 `0x118` 与 `0x108`，完成无搬移跨层重分区。

`0x118` 与 `0x108` 输出的 `i_cfg_scratch_banks` 与 `i_cfg_ia_banks` 接入 `ia_ps_channel_ram.sv` 后，直接驱动物理 Bank 0 至 Bank 7 的三级交叉开关译码：

1. **顶部 Scratchpad 直通译码（`bank_is_scratch[7:0]`）**：`bank_is_scratch[0]` 恒为 `0`，对物理块 `b = 1..7` 生成 `bank_is_scratch[b] = ((7 - b) < i_cfg_scratch_banks)`。当 `sp_bank_en = bank_is_scratch[b]` 为高时，该物理块的 4 个 128 位 × 128 行子段完全旁路 IA/PS 仲裁。12 位 Scratchpad 字地址 `i_sp_{rd,wr}_addr[11:0]` 按位拆解为：高 3 位 `sp_rel_bank = addr[11:9]`（经 `phys_b = 7 - sp_rel_bank` 自顶向下命中物理块）、中 2 位 `sp_chunk = addr[8:7]`（选通块内 4 个并行 128 位子段之一）、低 7 位 `sp_row = addr[6:0]`（索引子段内 128 行）。
2. **底部 IA 双口交织译码（`Bank 0..(ia_layout_banks - 1)`）**：对 `b < p_max_ia_banks` 生成 `ia_selected = !sp_bank_en && (b < ia_layout_banks)`。`ia_layout_banks = 1` 时仅占用 Bank 0 并启用奇偶双 4 KiB 子体拆分（按 `row[0]` 分流，2 路 IA 端口访问不同奇偶行时无冲突）；`ia_layout_banks = 2` 时按 `addr[0]` 在 Bank 0 与 Bank 1 间 2 路低位交织；`ia_layout_banks = 4` 时按 `addr[1:0]` 在 Bank 0 至 Bank 3 间 4 路低位交织。
3. **中部 PS 四通道并行译码（`Bank ia_layout_banks..(avail_banks - 1)`）**：部分和上限 `ps_bank_limit = avail_banks - ia_layout_banks`。4 路部分和端口（`channel = 0..3`）地址高段 `ps_{rd,wr}_hi = addr[11:7]` 与物理块偏移比对：满足 `!bank_is_scratch[b] && (ps_hi == b - ia_layout_banks)` 时命中物理块 `b`，4 个通道同时直连该物理块内的 4 个 128 位子段（`row = addr[6:0]`，写掩码恒为 `16'hFFFF`），单周期提供 512 位部分和读写带宽。

### 典型分区配置对照与具体数值地址映射示例

下表对照三种典型运行分区——实例 A1（`scratch_banks = 4, ia_banks = 2`）、实例 A2（`scratch_banks = 4, ia_banks = 1`）与实例 B（`scratch_banks = 6, ia_banks = 1`，复位默认）下的寄存器读回值、物理存储体归属与向量任务复用映射：

| 对比维度 | 实例 A1：`scratch_banks = 4, ia_banks = 2`（32 KiB + 32 KiB） | 实例 A2：`scratch_banks = 4, ia_banks = 1`（32 KiB + 32 KiB，大 PS 模式） | 实例 B：`scratch_banks = 6, ia_banks = 1`（复位默认，48 KiB + 16 KiB） |
| --- | --- | --- | --- |
| `0x118` / `0x108` 配置值 | `4` / `2`（`avail_banks = 4`） | `4` / `1`（`avail_banks = 4`） | `6` / `1`（`avail_banks = 2`，唯一合法 IA 块数） |
| `0x11C` / `0x100` / `0x138` / `0x134` 读回 | `0x8000` / `0x8000` / `0x4000` / `0x4000` | `0x8000` / `0x8000` / `0x2000` / `0x6000` | `0xC000` / `0x4000` / `0x2000` / `0x2000` |
| `bank_is_scratch[7:0]` 位图 | `8'b1111_0000` | `8'b1111_0000` | `8'b1111_1100` |
| Scratchpad 物理块与地址窗 | **Bank 7..4**（`sp_rel = 0..3`），`[0xF000_0000, 0xF000_8000)` | **Bank 7..4**（`sp_rel = 0..3`），`[0xF000_0000, 0xF000_8000)` | **Bank 7..2**（`sp_rel = 0..5`），`[0xF000_0000, 0xF000_C000)` |
| PS 物理块与容量 | **Bank 3..2**（`ps_off = 1, 0`），16 KiB（256 × 512b 行） | **Bank 3..1**（`ps_off = 2, 1, 0`），24 KiB（384 × 512b 行） | **Bank 1**（`ps_off = 0`），8 KiB（128 × 512b 行） |
| IA 物理块与交织模式 | **Bank 1..0**，16 KiB（`addr[0]` 2 路低位交织） | **Bank 0**，8 KiB（奇偶双 4 KiB 子体拆分） | **Bank 0**，8 KiB（奇偶双 4 KiB 子体拆分） |
| VCE 向量任务复用映射 | 权重占 IA 口 0（**Bank 0..1**），累加占 PS 四口（**Bank 2..3**），顶部 **Bank 7..4** 持续直通 | 权重占 IA 口 0（**Bank 0**），累加占 PS 四口（**Bank 1..3**），顶部 **Bank 7..4** 持续直通 | 权重占 IA 口 0（**Bank 0**），累加占 PS 四口（**Bank 1**），顶部 **Bank 7..2** 持续直通 |
| 三路物理块集合互斥关系 | `{7,6,5,4} ∩ {3,2} ∩ {1,0} = ∅` | `{7,6,5,4} ∩ {3,2,1} ∩ {0} = ∅` | `{7,6,5,4,3,2} ∩ {1} ∩ {0} = ∅` |

下面以具体数值展示上述配置在单时钟周期内的地址拆解与三路并发访存过程：

- **实例 A1（`scratch_banks = 4, ia_banks = 2`）单拍三路并发**：在同一时钟上升沿，第一路由 `npu_local_sram_router` 拦截对 `0xF000_2040` 的片上读事务，偏移字节为 `0x2040`（8256 字节），64 位拍地址 `addr[15:3] = 13'h0408`，右移 1 位得到 128 位字地址 `i_sp_rd_addr = 12'h204`（二进制 `001_00_0000100`），据此拆解出 `sp_rel_bank = 3'd1`、`sp_chunk = 2'd0`、`sp_row = 7'd4`，经自顶向下映射命中物理 **Bank 6**（`7 - 1 = 6`）的子段 0 第 4 行，并锁存 `sp_rd_phys_bank_q = 3'd6`、`sp_rd_chunk_q = 2'd0`；第二路由 `ps_frame_store` 对逻辑 512 位行地址 `12'h00C`（`ps_hi = 0`、`row = 12`）发起 4 通道部分和累加读写，经 `b = ia_layout_banks + ps_hi = 2 + 0 = 2` 命中物理 **Bank 2** 内部 4 个并行子段的第 12 行，锁存 `ps_return_select_q[3:0] = 2`；第三路由 `ia_loader` 通过双输入激活端口分别读取逻辑字地址 `12'h00A`（偶）与 `12'h00B`（奇），按最低位 `addr[0]` 分别命中物理 **Bank 0** 与 **Bank 1** 的第 5 行（`addr >> 1 = 5`）。三路访问落在完全不相交的物理存储体集合，各自 1R1W 端口同步触发，下一拍经 `o_sp_rd_data`、`o_ps_read_data[3:0]` 与 `o_ia_read_data[1:0]` 独立返回。
- **实例 B（`scratch_banks = 6, ia_banks = 1`）单拍三路并发与无搬移重分区**：当网络前段需要 48 KiB 暂存区容纳高分辨率激活时，第一路由 `npu_local_sram_router` 拦截对高地址 `0xF000_A088` 的 64 位写事务，64 位拍地址为 `13'h1411`（最低位 `1` 表示高 64 位半字），对应 128 位字地址 `i_sp_wr_addr = 12'hA08`（`sp_rel_bank = 3'd5`、`sp_chunk = 2'd0`、`sp_row = 7'd8`），写掩码为 `{s_axi_wstrb, 8'h00}`，经 `phys_b = 7 - 5 = 2` 写入物理 **Bank 2** 子段 0 第 8 行的高 8 字节；第二路由 `ps_frame_store`（或向量模式下的 `vector_shared_store`）对逻辑地址 `ps_hi = 0` 执行 512 位部分和读写，经 `b = 1 + 0 = 1` 命中物理 **Bank 1** 内的 4 个并行子段；第三路由 `ia_loader`（或 VCE 权重端口）访问物理 **Bank 0**，双端口按 `row[0]` 分别命中奇偶两个 4 KiB 子体。从实例 B 切换至实例 A1 或 A2 时，位于 `[0xF000_0000, 0xF000_8000)` 区间内的活跃特征图始终驻留在物理 **Bank 7..4**，仅释放 **Bank 2..3** 划归底部共享池，跨层重分区过程不产生任何片上数据搬移。

![源与目的地址安全重叠及动态静态随机存取存储器分区](figures/src_dst_overlap_sram.png)

## 两级先块选后存储体选读返回瘦身与时序优化

在统一 64 KiB 八存储体结构中，除 Bank 0 外的 7 个物理存储体各自包含 4 个 128 位子段，跨层暂存区读返回端口 `o_sp_rd_data` 若直接对全部 `7 × 4 = 28` 路 128 位数据做扁平化多路选择，会引入高扇出与深层 LUT 级联。[`ia_ps_channel_ram.sv`](../rtl/npu/buffers/ia_ps_channel_ram.sv) 的 `g_sp_rd_return` 生成块采用两级“先块选后存储体选”（chunk-then-bank）多路复用架构，将读返回路径组合逻辑级数收敛至不超过 7 级：

1. **四分片复制选择寄存器**：模块将 128 位 `o_sp_rd_data` 切分为 `p_sp_ret_slices = 4` 个 32 位切片（`p_sp_slice_bits = 32`）。每个切片单独复制一份 2 位子段选择寄存器 `sp_rd_chunk_q` 与 3 位物理存储体选择寄存器 `sp_rd_phys_bank_q`，并施加 `(* equivalent_register_removal = "no", max_fanout = 64 *)` 综合属性，避免跨切片高扇出布线拥塞。
2. **第一级块内子段选择（`g_sp_chunk_mux`）**：对每个物理存储体 `sb_r = 1..7`，在各 32 位切片内先由 `sp_rd_chunk_q` 从 4 个子段中选出对应的 32 位输出 `sp_bank_slice_rd[sb_r] = sp_bank_chunk_rd_data[sb_r][sp_rd_chunk_q][sl*32 +: 32]`；Bank 0 恒不划入暂存区，其切片输出固定置零（`sp_bank_slice_rd[0] = 32'd0`）。
3. **第二级跨存储体选择**：在各 32 位切片内由 `sp_rd_phys_bank_q` 从 8 路 32 位切片 `sp_bank_slice_rd[0..7]` 中选通最终数据，四片并行拼接输出 128 位 `o_sp_rd_data`。
4. **控制译码与比较链路优化**：模块对部分和相对存储体有效性采用预译码寄存器 `ps_rel_valid_q`，对输入激活布局采用独热寄存器 `ia_layout_1_q`、`ia_layout_2_q` 与 `ia_layout_4_q`，对输入激活与部分和同址冲突检测采用 3 位分段并行相等比较（`g_ia_row_compare`、`g_ps_addr_eq_chunk`），对部分和越界判断采用两级 LUT6 范围比较（`g_ps_range_8`），协同压低整体关键路径逻辑深度。

![固定通道共享存储三路分区与先块选后存储体选结构](rtl_manual/figures/buffers/channel-ram-routing.png)

## 本地地址窗路由与位宽桥接

[`npu_local_sram_router.sv`](../rtl/axi_top/npu_local_sram_router.sv) 部署在 NPU 合并 AXI4 主端口（`s_axi_*`）与外部 AXI4 互联总线（`m_ext_axi_*`）之间，直接桥接至 `npu_top` 内部唯一 64 KiB 统一共享存储池的 128 位跨层暂存区端口。

### `0xF000_0000` 地址拦截规则

模块默认参数为 `BUS_WIDTH = 64`、`LOCAL_SRAM_BYTES = 65536`、`LOCAL_BASE_ADDR = 32'hF000_0000`。有效窗口长度 `eff_sram_bytes` 取动态输入 `i_local_sram_bytes`（来自 `0x11C`）与 `LOCAL_SRAM_BYTES` 的较小值，窗口上界为 `local_end_addr = LOCAL_BASE_ADDR + eff_sram_bytes`。每笔 AXI4 读地址（`s_axi_araddr`）与写地址（`s_axi_awaddr`）均由组合函数 `is_local_addr` 判定：

- 仅当 `eff_sram_bytes != 0` 且 `LOCAL_BASE_ADDR <= addr < local_end_addr` 时判定命中本地暂存区（例如 `scratch_banks = 4` 时拦截 `[0xF000_0000, 0xF000_8000)`，`scratch_banks = 6` 时拦截 `[0xF000_0000, 0xF000_C000)`）；
- 命中事务由本地桥接通道直接处理，不向外部 AXI4 总线发出 `m_ext_axi_arvalid` 或 `m_ext_axi_awvalid`；
- 未命中事务无等待气泡直通外部 AXI4 总线；当 `ENABLE_LOCAL_SRAM = 0`、`LOCAL_SRAM_BYTES = 0` 或运行时 `i_local_sram_bytes = 0`（`0x118` 写为 `0`）时，全部访问均透传至外部主存。

### 顺序读写队列与 64b↔128b 位宽桥接原理

路由器在写路径与读路径分别维护深度为 8 的顺序事务队列（`WR_Q_DEPTH = 8`、`RD_Q_DEPTH = 8`），确保混合发出本地暂存区事务与外部主存事务时，读数据通道与写响应通道严格遵循 AXI4 顺序返回语义。在 64 位总线配置下，每拍字节偏移为 `BEAT_SHIFT = $clog2(8) = 3`，64 位拍地址宽度 `SRAM_ADDR_W = 13`（取 `addr[15:3]`），对应统一存储池 12 位 128 位字地址 `SP_ADDR_WIDTH = 12`（取拍地址高 12 位 `[12:1]`）：

- **写路径（64 位至 128 位扩展，零等待突发写）**：写地址握手后将 `aw_is_local` 与起始 64 位拍地址 `s_axi_awaddr[15:3]` 压入写队列。队首命中本地暂存区时，路由器直接置高 `s_axi_wready = 1'b1` 接收写数据拍，并随每拍自增 `wr_w_beat_addr`。桥接层通过如下组合映射驱动统一存储池写端口：
  - 128 位字地址：`o_sp_wr_addr = wr_w_beat_addr[12:1]`；
  - 128 位写数据复制：`o_sp_wr_data = {s_axi_wdata, s_axi_wdata}`；
  - 16 位逐字节写掩码：`o_sp_wr_mask` 在 `wr_w_beat_addr[0]` 为 1 时取 `{s_axi_wstrb, 8'h00}`（写入高 8 字节），为 0 时取 `{8'h00, s_axi_wstrb}`（写入低 8 字节），不干扰同一 128 位字的另一半。
  末拍（`s_axi_wlast`）写入完成后，本地写响应计数 `wr_local_b_cnt_q` 递增并按队首顺序返回 `s_axi_bresp = 2'b00`（`OKAY`）。
- **读路径（128 位至 64 位截选，单周期同步读）**：读地址握手后将 `ar_is_local`、起始 64 位拍地址与突发长度 `s_axi_arlen` 压入读队列。队首命中本地暂存区时，读状态机驱动 `o_sp_rd_en = 1'b1` 与 `o_sp_rd_addr = sram_raddr[12:1]`，同时在同拍将半字选择位 `sram_raddr[0]` 寄存至 `loc_r_lane_q`；下一时钟周期统一存储池同步返回 128 位数据 `i_sp_rd_data`，路由器依据 `loc_r_lane_q` 选通高 64 位 `i_sp_rd_data[127:64]` 或低 64 位 `i_sp_rd_data[63:0]` 返回 `s_axi_rdata`，并支持连续本地读突发无气泡衔接。

![三路共享静态随机存取存储器仲裁与地址重叠时序](figures/timing_sram_router_overlap.png)

## 端口译码与模块实际接口映射

共享存储阵列接收 2 路输入激活端口、4 路部分和端口与 1 路跨层暂存区端口。未配置状态下的输入激活/部分和访问、越界访问以及同地址读写冲突均锁存容量错误（`o_capacity_fault` / `capacity_fault`）并禁止冲突写入，重新配置后清除错误状态。

| 实现模块 | 输入激活地址单位 | 部分和端口地址单位 | 部分和端口含义 | 跨层暂存区地址拆解 |
| --- | --- | --- | --- | --- |
| 固定通道 `ia_ps_channel_ram` | 128 位字 | 512 位部分和行 | 4 个通道分别对应物理存储体内的 4 个 128 位并行段 | 高位 `sp_rel_bank` 自顶向下选块，中 2 位 `sp_chunk` 选并行段，低位 `sp_row` 选段内行 |
| 轮转共享 `ia_ps_shared_ram` | 128 位字 | 128 位字 | 高位选择部分和相对存储体，低位选择存储体内行号 | 高位 `sp_rel_bank` 自顶向下选块，低位 `sp_row` 选存储体内 128 位行 |

在物理实现上，`ia_ps_channel_ram`、`ia_ps_shared_ram` 与 `npu_local_sram_router` 在 `npu_top` 与顶层 AXI 封装之间的端口对应关系如下表所示：

| 逻辑通道 | `ia_ps_channel_ram.sv` 实际端口 | `ia_ps_shared_ram.sv` 实际端口 | `npu_local_sram_router.sv` 实际端口 | 位宽与方向说明 |
| --- | --- | --- | --- | --- |
| 动态分区配置 | `i_cfg_valid`、`i_cfg_ia_banks`、`i_cfg_scratch_banks`、`i_access_enable`、`o_capacity_fault` | `cfg_valid`、`cfg_ia_banks`、`cfg_scratch_banks`、`capacity_fault` | `i_local_sram_bytes`（32 位动态窗口字节数） | `npu_top` 由 `REG_SHARED_SCRATCH_BANKS` 与 `REG_SHARED_SCRATCH_BYTES` 同步驱动 |
| 输入激活端口（2 路） | `i_ia_read_en[1:0]`、`i_ia_write_en[1:0]`、`i_ia_read_addr[2]`、`i_ia_write_addr[2]`、`o_ia_read_data[2]`、`i_ia_write_data[2]`、`i_ia_shared_write_data`、`i_ia_write_mask[2]` | `ia_read_en[1:0]`、`ia_write_en[1:0]`、`ia_read_addr[0:1]`、`ia_write_addr[0:1]`、`ia_read_data[0:1]`、`ia_write_data[0:1]`、`ia_write_mask[0:1]` | 不直连 | 128 位数据宽，16 位逐字节写掩码；矩阵与向量引擎互斥复用 |
| 部分和端口（4 路） | `i_ps_read_en[3:0]`、`i_ps_write_en[3:0]`、`i_ps_read_addr[4]`、`i_ps_write_addr[4]`、`o_ps_read_data[4]`、`i_ps_write_data[4]` | `ps_read_en[3:0]`、`ps_write_en[3:0]`、`ps_read_addr[0:3]`、`ps_write_addr[0:3]`、`ps_read_data[0:3]`、`ps_write_data[0:3]` | 不直连 | 4 × 128 位并行数据，写入掩码固定全 1；上游与结果环桥按优先级仲裁 |
| 跨层暂存区读端口 | `i_sp_rd_en`、`i_sp_rd_addr`、`o_sp_rd_data` | `sp_rd_en`、`sp_rd_addr`、`sp_rd_data` | `o_sp_rd_en`、`o_sp_rd_addr`、`i_sp_rd_data` | 128 位同步读（1 拍返回），地址宽度 `SP_ADDR_WIDTH = $clog2(TOTAL_BYTES / 16)` |
| 跨层暂存区写端口 | `i_sp_wr_en`、`i_sp_wr_addr`、`i_sp_wr_data`、`i_sp_wr_mask` | `sp_wr_en`、`sp_wr_addr`、`sp_wr_data`、`sp_wr_mask` | `o_sp_wr_en`、`o_sp_wr_addr`、`o_sp_wr_data`、`o_sp_wr_mask` | 128 位写数据与 16 位逐字节掩码，支持 64 位 AXI4 突发无等待写入 |
| AXI4 主从互联 | 不直连 | 不直连 | `s_axi_*`（来自 NPU 合并主端口）、`m_ext_axi_*`（去往外部总线） | 32 位地址、64 位数据、8 深度顺序读写队列 |

在时序与存储体实例化方面，`ia_ps_shared_ram` 按物理块角色（Bank 0 纯输入激活、Bank 1 至 3 角色共享、Bank 4 及以上纯部分和）解耦仲裁，并采用寄存器化两级 4:1 选择实现部分和读返回；`ia_ps_channel_ram` 对每个可分配物理块内的 4 个 128 位段分别执行 `sp_bank_en` 互斥切换，采用两级先块选后存储体选多路复用返回 `o_sp_rd_data`，保证跨层暂存区与输入激活/部分和通路均维持单周期同步读出。`ia_loader_cache_mgr` 将输入激活写命令的地址、数据、字节掩码与使能一并寄存，下一时钟边沿写入物理存储体，每周期可稳定接收一条写命令。

## 向量任务共享存储访问

`npu_top` 在矩阵任务与向量任务之间互斥切换共享存储的输入激活与部分和端口访问权，同时保留顶部跨层暂存区供 AXI4 本地路由继续驻留层间激活。向量计算引擎（VCE）通过 [`vector_shared_store.sv`](../rtl/npu/buffers/vector_shared_store.sv) 访问共享存储池，深度卷积权重存入输入激活分区，量化前的 32 位整数结果存入部分和分区。

`vector_shared_store` 同步接收 `i_cfg_scratch_banks` 信号并计算当前可供输入激活与部分和使用的存储体数 `avail_banks = p_banks - i_cfg_scratch_banks`。其端口映射与容量规则如下：

- **权重端口（128 位）**：直接映射至共享存储的输入激活端口 0，地址单位为 16 字节，通过 16 位字节掩码控制有效通道写入。
- **部分和端口（512 位）**：展开为 4 个并行 128 位部分和端口，地址单位为 64 字节。固定通道模式下四口共享同一 512 位行号，且每块物理存储体已内置 4 条并行通道，因此至少仅需保留 1 个部分和存储体（`p_min_ps_banks = 1`），可直接兼容 `cfg_scratch_banks = 6` 的高暂存区模式；轮转模式下将逻辑行号映射到前 4 个部分和存储体，至少需保留 4 个部分和存储体（`p_min_ps_banks = 4`）。
- **状态与容错**：读取数据由底层物理存储输出寄存器保持，适配模块仅维护配置上限、读有效标志与同址冲突检测状态。默认 49 个卷积核位置、16 个通道需 784 字节，1 个 2 KiB 或 8 KiB 输入激活存储体即可容纳；当前累加值保留在向量引擎内部工作寄存器中。完整的向量执行时序与控制职责见 [向量计算引擎](vector_engine.md)。

## 目标配置与数据容量

| 目标平台 | 配置文件 | 默认存储体大小 | 默认存储体数量 | 默认共享数据容量 | 支持的存储体大小 |
| --- | --- | ---: | ---: | ---: | --- |
| 统一 64 KiB 三路共享默认架构（RTL `ia_ps_channel_ram` / `npu_local_sram_router`） | 顶层参数默认 | 8 KiB | 8 | 64 KiB | 8 KiB（支持 0 至 48 KiB 动态暂存区） |
| 通用及 ASIC 工程默认 | [`config/npu.mk`](../config/npu.mk) | 2 KiB | 9 | 18 KiB | 2、4、8 KiB |
| Xilinx 7 series FPGA 工程默认 | [`config/npu_fpga.mk`](../config/npu_fpga.mk) | 8 KiB | 7 | 56 KiB | 8 KiB |

Makefile 配置流程支持 6 至 9 个存储体，字段 `SHARED_BANK_BYTES` 以字节计（公开取值为 2048、4096、8192），FPGA 工程入口要求 8192 字节以匹配双 `RAMB36E1` 完整数据容量。在统一 64 KiB 架构部署时，将 `SHARED_BANK_BYTES=8192` 与 `SHARED_BANK_COUNT=8` 传入顶层参数，即可在不增加额外片上存储阵列的前提下提供 8 × 8 KiB 三路动态共享池。

共享逻辑数据字节数为 `SHARED_BANK_BYTES × SHARED_BANK_COUNT`，单存储体 128 位行数为 `SHARED_BANK_BYTES / 16`。该总量覆盖输入激活、部分和与跨层暂存区三路共享数据；部分和目录、标签、控制寄存器、输出先进先出缓冲与片外主存单独统计。外部 AXI4 总线支持 32 位或 64 位，内部共享存储体接口恒为 128 位，AXI-Lite 控制总线固定为 32 位数据与 16 位地址。

## ASIC 静态随机存取存储器宏映射

ASIC 综合路径使用 [`smic40_sram_1r1w`](../asic/rtl/smic40_sram_1r1w.sv)，共享存储体的 `MACRO_DEPTH = 128`。单个 `RAMTP128X16` 宏提供 128 行 × 16 位（256 字节），8 个宏并排构成 128 位数据宽，深度扩展按完整 128 行组堆叠：

| 单存储体容量 | 128 位行数 | 深度组数 | 每存储体宏数量 | 八存储体宏数量 | 八存储体物理数据容量 |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 2 KiB | 128 | 1 | 8 | 64 | 16 KiB |
| 4 KiB | 256 | 2 | 16 | 128 | 32 KiB |
| 8 KiB | 512 | 4 | 32 | 256 | 64 KiB |

任意合法存储体数量下的宏总数为 `SHARED_BANK_COUNT × 8 × (SHARED_BANK_BYTES / 2048)`，物理数据位与逻辑数据位完全相等，不存在因字宽或深度取整导致的空置容量。[`check_asic_mapping.py`](../verif/ia/cases/shared_ia_ps/check_asic_mapping.py) 通过实际展开共享存储与宏封装核对 3 种存储体大小与 4 种存储体数量（共 12 组配置）的宏数量、端口位宽与时钟控制连接，实际时序、面积与功耗由 [ASIC 综合流程](../asic/README.md) 评估：

```bash
python3 verif/ia/cases/shared_ia_ps/check_asic_mapping.py \
  --yosys /path/to/yosys --out build/shared_ram_mapping/asic
```

## FPGA 块随机存取存储器映射

全库 RTL 代码遵循“不强制指定 `ram_style` 与 `p_ram_style`”的统一实现原则。`ia_ps_channel_ram.sv` 与 `ia_ps_shared_ram.sv` 中的全部 `regfile` 实例（包括 Bank 0 奇偶子存储体 `u_ia_sub_ram`、整块存储体 `u_ia_ram` 以及可分配/部分和通道子段 `u_ram`）均省略 `.p_ram_style(...)` 参数且不附加 `(* ram_style = ... *)` 综合属性，使 Vivado 与 Yosys 综合工具依据存储阵列的同步读写模板、位宽和深度自然推断目标存储原语，同时避免工具在跨工艺移植或小容量子阵列优化时受强制属性干扰。

在 Xilinx 7 series FPGA 平台上，每个 8 KiB 存储体（128 位 × 512 行）由综合工具自动映射为 2 个 `RAMB36E1` 原语，每个原语配置为简单双端口（SDP）模式，提供 512 行 × 64 位数据以及 512 行 × 8 位奇偶校验位（参见 [AMD UG953：RAMB36E1](https://docs.amd.com/r/2025.2-English/ug953-vivado-7series-libraries/RAMB36E1)）：

| 存储体数量 | `RAMB36E1` 数量 | 完整数据容量 | 独立奇偶校验容量 | 数据与校验总容量 | 未使用数据容量 |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 6 | 12 | 48 KiB | 6 KiB | 54 KiB | 0 |
| 7 | 14 | 56 KiB | 7 KiB | 63 KiB | 0 |
| 8 | 16 | 64 KiB | 8 KiB | 72 KiB | 0 |
| 9 | 18 | 72 KiB | 9 KiB | 81 KiB | 0 |

每个数据地址与数据位均可寻址，数据容量利用率为 100%，奇偶校验写入端保持为零且不计入软件可见存储空间。[`check_shared_ram.py`](../fpga/vivado/tflm_ai_dsa_soc/scripts/check_shared_ram.py) 调用 Yosys `read_slang` 与 `synth_xilinx -family xc7` 核验 6 至 9 存储体配置下的 `RAMB36E1` 映射数量、SDP 模式与零 `RAMB18E1`/LUTRAM 占用：

```bash
python3 fpga/vivado/tflm_ai_dsa_soc/scripts/check_shared_ram.py \
  --yosys /path/to/yosys --out build/shared_ram_mapping/fpga
```

FPGA 工程配置测试覆盖默认配置、环境变量覆盖、AXI32/AXI64 位宽以及工程导出与重开检查：

```bash
python3 fpga/vivado/tflm_ai_dsa_soc/scripts/test_npu_config.py \
  --out build/shared_ram_mapping/fpga_configuration \
  --picorv32 /path/to/picorv32
```

## 软件容量模型与展开核查

输入激活双缓冲容量按紧凑 8 位 `512R` 字节或 16 位 `1024R` 字节核算，部分和空间按扣除顶部跨层暂存区后的实际部分和存储体数及 1024 行目录上限计算。原始 32 位（RAW32）中间行上限为 4 个 128 位字，严格 24 位与 16 位上限分别为 3 个与 2 个字，详细容量推导见 [容量说明](capacity.md) 与 [硬件架构](architecture.md)。

[`scripts/capacity/model.py`](../scripts/capacity/model.py) 中的 `physical_shared_memory` 报告字段如下：

| 字段 | 含义 |
| --- | --- |
| `logical_data_bytes` | 共享存储池逻辑数据总容量 |
| `asic.macro_count` | `RAMTP128X16` 物理宏实例数量 |
| `asic.allocated_data_bytes` | ASIC 宏提供的物理数据容量 |
| `asic.unused_data_bytes` | ASIC 宏中未使用的数据容量 |
| `fpga.primitive_count` | `RAMB36E1` 原语实例数量 |
| `fpga.allocated_data_bytes` | FPGA 块存储提供的数据容量 |
| `fpga.unused_data_bytes` | 未使用的数据容量 |
| `fpga.parity_bytes` | 独立奇偶校验位容量 |
| `fpga.compatible` | 当前配置是否满足 FPGA 8 KiB 存储体要求 |

完整 NPU 逻辑数组与时序状态尺寸由 [`check_elaboration.py`](../verif/capacity/cases/capacity/check_elaboration.py) 核查：

```bash
make capacity-show NPU_CONFIG=config/npu.mk
make capacity-show NPU_CONFIG=config/npu_fpga.mk

python3 verif/capacity/cases/capacity/check_elaboration.py \
  --config config/npu_fpga.mk --verilator /path/to/verilator \
  --output-root build/shared_ram_mapping/npu_elaboration
```
