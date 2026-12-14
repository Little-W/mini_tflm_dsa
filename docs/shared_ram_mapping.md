# 统一共享静态随机存取存储器的物理映射与路由机制

神经网络处理器（NPU）片上不再设置独立的跨层暂存区（Scratchpad）物理存储阵列，而是将全部 64 KiB 片上数据存储统一组织为 8 个 8 KiB 物理存储体（每个存储体宽 128 位、深 512 行），在输入激活（IA）、部分和（PS）与跨层暂存区三类用途之间按存储体粒度动态共享。底层物理存储阵列在 [`ia_ps_channel_ram.sv`](../rtl/npu/buffers/ia_ps_channel_ram.sv)（固定四通道实现，默认启用）与 [`ia_ps_shared_ram.sv`](../rtl/npu/buffers/ia_ps_shared_ram.sv)（轮转共享实现）中提供两种 RTL 实现，顶层配合 [`npu_local_sram_router.sv`](../rtl/axi_top/npu_local_sram_router.sv) 完成 `0xF000_0000` 本地地址窗的 AXI4 拦截与 64 位至 128 位位宽桥接。

## 三路统一存储池与动态边界划分

在默认 64 KiB（8 × 8 KiB 存储体）配置下，物理存储体编号为 Bank 0 至 Bank 7。系统在任务配置阶段按存储体边界实施严格互斥划分，确保输入激活、部分和与跨层暂存区之间不发生跨用途端口争用：

1. **底部输入激活区（Bank 0 至 `ia_layout_banks - 1`）**：Bank 0 始终归属输入激活，宽度为 128 位并支持 16 位逐字节写掩码；当 `ia_ps_channel_ram` 处于 `p_bank_bytes >= 8192` 且仅分配 1 个输入激活存储体的配置时，Bank 0 内部按行号最低位拆分为奇偶两个 128 位 × 256 行子存储体，以支持两个输入激活端口并发访问。软件在任务启动前可为输入激活分配 1、2 或 4 个存储体（总存储体数达到 8 且扣除顶部暂存区后满足约束时允许 4 块），多块配置下采用低位交织映射。
2. **中部部分和区（Bank `ia_layout_banks` 至 `p_banks - 1 - cfg_scratch_banks`）**：扣除底部输入激活区与顶部跨层暂存区后的剩余物理存储体全部划归部分和存储。在固定通道实现中，除 Bank 0 外的每个物理存储体进一步切分为 4 个 128 位 × `p_chunk_rows` 并行段（8 KiB 存储体对应 4 × 128 行），直接支撑 512 位宽部分和行单周期并行读写；在轮转实现中，部分和按高位相对块号顺序映射至对应物理存储体。
3. **顶部跨层暂存区（Bank `p_banks - cfg_scratch_banks` 至 `p_banks - 1`）**：跨层暂存区采用**自顶向下映射**规则，逻辑相对块号 `sp_rel_bank = 0` 映射至最高编号物理块 `p_banks - 1`（8 块配置下为 Bank 7），`sp_rel_bank = 1` 映射至 Bank 6，一般地，物理块 `sb`（`1 <= sb < p_banks`）归属暂存区的条件为 `(p_banks - 1 - sb) < cfg_scratch_banks`，且 Bank 0 恒不划入暂存区。

自顶向下映射使跨层暂存区的低偏移地址区间固定驻留在高编号物理存储体中。当神经网络推理进入中后段通道数增大的卷积层时，软件通过寄存器将 `cfg_scratch_banks` 由 6 调降至 4，位于低地址 32 KiB 区间 `[0xF000_0000, 0xF000_8000)` 内的活跃特征图继续保持在 Bank 7 至 Bank 4，无需任何片上数据搬移，而被释放的 Bank 2 与 Bank 3 立即并入中间部分和区，使部分和容量从 8 KiB 扩展至 24 KiB。

![源与目的地址安全重叠及动态静态随机存取存储器分区](figures/src_dst_overlap_sram.png)

### 动态边界控制寄存器

软件通过 AXI-Lite 控制寄存器组动态调整顶部跨层暂存区与底部输入激活/部分和区之间的物理边界：

| 寄存器名 | 字节偏移 | 访问属性 | 功能说明 |
| --- | --- | --- | --- |
| `REG_SHARED_TOTAL_BYTES` | `0x100` | 只读 | 共享物理存储池总字节容量（默认 65536） |
| `REG_SHARED_BANK_BYTES` | `0x104` | 只读 | 单个物理存储体字节容量（FPGA 与统一 64 KiB 配置为 8192） |
| `REG_SHARED_IA_BANKS` | `0x108` | 读/写 | 当前分配给输入激活区的物理存储体数量（合法值 1、2 或 4） |
| `REG_SHARED_IA_BANK_MASK` | `0x10c` | 只读 | 在当前 `REG_SHARED_SCRATCH_BANKS` 约束下允许配置的输入激活块数位掩码 |
| `REG_SHARED_SCRATCH_BANKS` | `0x118` | 读/写 | 分配给顶部跨层暂存区的物理存储体数量，对应 C 宏 `NPU_REG_SHARED_SCRATCH_BANKS` |
| `REG_SHARED_SCRATCH_BYTES` | `0x11c` | 只读 | 当前生效的跨层暂存区字节容量（`cfg_shared_scratch_banks_q * SHARED_BANK_BYTES`） |

在 `npu_axil_reg_if.sv` 中，配置合法性要求扣除顶部暂存区后的可用存储体数 `avail_banks = p_banks - cfg_scratch_banks` 满足 `cfg_ia_banks + cfg_scratch_banks + SHARED_MIN_PS_BANKS <= p_banks`（固定四通道模式下 `SHARED_MIN_PS_BANKS = 1`，轮转模式下为 4）。在 8 × 8 KiB 配置下，`REG_SHARED_SCRATCH_BANKS` 合法取值为 `0..6`（对应 0 至 48 KiB 暂存区容量），复位时按参数 `LOCAL_SRAM_RST_BANKS` 初始化（典型默认 6 块 48 KiB 暂存区，保留 1 块输入激活与 1 块部分和）。若软件增大 `REG_SHARED_SCRATCH_BANKS` 导致与当前 `REG_SHARED_IA_BANKS` 之和超出可用存储体上限，硬件在同一写周期内自动将 `cfg_shared_ia_banks_q` 回退为 1；当 `REG_SHARED_SCRATCH_BANKS` 写为 0 时，本地地址拦截关闭，全部 64 KiB 容量归输入激活与部分和共用。在硬件命令流模式下，驱动通过 `WAIT_IDLE` 指令等待前一层流水排空后顺序写入 `0x118` 与 `0x108`，完成无搬移跨层重分区。

## 本地地址窗路由与位宽桥接

[`npu_local_sram_router.sv`](../rtl/axi_top/npu_local_sram_router.sv) 部署在 NPU 合并 AXI4 主端口（`s_axi_*`）与外部 AXI4 互联总线（`m_ext_axi_*`）之间，直接桥接至 `npu_top` 内部唯一 64 KiB 统一共享存储池的 128 位跨层暂存区端口。

### 地址拦截规则

模块默认参数为 `BUS_WIDTH = 64`、`LOCAL_SRAM_BYTES = 65536`、`LOCAL_BASE_ADDR = 32'hF000_0000`。有效窗口长度 `eff_sram_bytes` 取动态输入 `i_local_sram_bytes` 与 `LOCAL_SRAM_BYTES` 的较小值，窗口上界为 `local_end_addr = LOCAL_BASE_ADDR + eff_sram_bytes`。每笔 AXI4 读地址（`s_axi_araddr`）与写地址（`s_axi_awaddr`）均由组合函数 `is_local_addr` 判定：

- 仅当 `eff_sram_bytes != 0` 且 `LOCAL_BASE_ADDR <= addr < local_end_addr` 时判定命中本地暂存区；
- 命中事务由本地桥接通道直接处理，不向外部 AXI4 总线发出 `m_ext_axi_arvalid` 或 `m_ext_axi_awvalid`；
- 未命中事务零气泡直通外部 AXI4 总线；当 `ENABLE_LOCAL_SRAM = 0`、`LOCAL_SRAM_BYTES = 0` 或运行时 `i_local_sram_bytes = 0` 时，全部访问均透传至外部主存。

### 顺序读写队列与位宽转换

路由器在写路径与读路径分别维护深度为 8 的顺序事务队列（`WR_Q_DEPTH = 8`、`RD_Q_DEPTH = 8`），以保证本地暂存区事务与外部主存事务严格按 AXI4 发出顺序返回响应：

- **写路径（64 位至 128 位扩展，零等待突发写）**：写地址握手后记录 `wr_q_local` 与 64 位拍基址 `s_axi_awaddr[BEAT_SHIFT +: SRAM_ADDR_W]`。本地写数据拍直接置高 `s_axi_wready` 接收数据，并按 64 位拍地址自增 `wr_w_beat_addr`；送往统一存储池的 128 位字地址取 `wr_w_beat_addr[SRAM_ADDR_W-1:1]`，写数据复制为 `{s_axi_wdata, s_axi_wdata}`，16 位字节掩码依据最低位 `wr_w_beat_addr[0]` 生成 `{s_axi_wstrb, 8'h00}`（高 64 位半字）或 `{8'h00, s_axi_wstrb}`（低 64 位半字）。末拍写入完成后，本地写响应计数器 `wr_local_b_cnt_q` 递增并按队首顺序返回 `2'b00`（`OKAY`）。
- **读路径（128 位至 64 位截选，单周期同步读）**：读地址握手后记录 `rd_q_local`、起始拍地址与突发长度 `s_axi_arlen`。状态机在队首命中本地暂存区时连续驱动 `o_sp_rd_en` 与 128 位字地址 `sram_raddr[SRAM_ADDR_W-1:1]`，并在同拍将低位半字选择标志 `sram_raddr[0]` 寄存至 `loc_r_lane_q`；下一时钟周期根据 `loc_r_lane_q` 从 `i_sp_rd_data` 中选出 `[127:64]` 或 `[63:0]` 驱动 `s_axi_rdata`，同时支持连续本地读突发无缝衔接。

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
| 跨层暂存区写端口 | `i_sp_wr_en`、`i_sp_wr_addr`、`i_sp_wr_data`、`i_sp_wr_mask` | `sp_wr_en`、`sp_wr_addr`、`sp_wr_data`、`sp_wr_mask` | `o_sp_wr_en`、`o_sp_wr_addr`、`o_sp_wr_data`、`o_sp_wr_mask` | 128 位写数据与 16 位逐字节掩码，支持 64 位 AXI4 突发零等待写入 |
| AXI4 主从互联 | 不直连 | 不直连 | `s_axi_*`（来自 NPU 合并主端口）、`m_ext_axi_*`（去往外部总线） | 32 位地址、64 位数据、8 深度顺序读写队列 |

在时序优化方面，`ia_ps_shared_ram` 按物理块角色（Bank 0 纯输入激活、Bank 1 至 3 角色共享、Bank 4 及以上纯部分和）解耦仲裁，并采用寄存器化两级 4:1 选择实现部分和读返回；`ia_ps_channel_ram` 对每个可分配物理块内的 4 个 128 位段分别执行 `sp_bank_en` 互斥切换，并将 `i_sp_rd_en` 对应的物理块号与段号寄存至 `sp_rd_phys_bank_q` 与 `sp_rd_chunk_q`，保证跨层暂存区与输入激活/部分和通路均维持单周期同步读出。`ia_loader_cache_mgr` 将输入激活写命令的地址、数据、字节掩码与使能一并寄存，下一时钟边沿写入物理存储体，每周期可稳定接收一条写命令。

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

Makefile 配置流程支持 6 至 9 个存储体，字段 `SHARED_BANK_BYTES` 以字节计（公开取值为 2048、4096、8192），FPGA 工程入口要求 8192 字节以匹配双 `RAMB36E1` 完整数据容量。在统一 64 KiB 架构部署时，将 `SHARED_BANK_BYTES=8192` 与 `SHARED_BANK_COUNT=8` 传入顶层参数，即可在零额外片上存储阵列开销下提供 8 × 8 KiB 三路动态共享池。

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

FPGA 路径保持 `ram_style = "block"`。每个 8 KiB 存储体（128 位 × 512 行）精确映射为 2 个 `RAMB36E1` 原语，每个原语配置为简单双端口（SDP）模式，提供 512 行 × 64 位数据以及 512 行 × 8 位奇偶校验位（参见 [AMD UG953：RAMB36E1](https://docs.amd.com/r/2025.2-English/ug953-vivado-7series-libraries/RAMB36E1)）：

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
