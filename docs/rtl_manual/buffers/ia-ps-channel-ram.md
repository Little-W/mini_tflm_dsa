# `ia_ps_channel_ram`

源码：[`ia_ps_channel_ram.sv`](../../../rtl/npu/buffers/ia_ps_channel_ram.sv)。模块将统一片上存储池组织为固定通道结构的物理存储体，在输入激活（IA）、部分和（PS）与片上共享暂存区（Scratchpad）三类用途之间按物理存储体粒度实施动态互斥划分。默认参数配置为 `p_total_bytes = 65536` 与 `p_bank_bytes = 8192`，共包含 8 个 8 KiB 物理存储体（总容量 64 KiB）。

![固定通道共享存储三路动态分区与两级先块选后存储体选读返回结构](../figures/buffers/channel-ram-routing.png)

图源：[channel-ram-routing.drawio](../figures/buffers/channel-ram-routing.drawio)。图示 64 KiB 八存储体阵列的逻辑端口接入、Bank 0 奇偶拆分、Bank 1 至 Bank 7 的 4 子段并行结构以及跨层暂存区两级先块选后存储体选读返回通路。

## 三路动态分区与地址映射机制

`ia_ps_channel_ram` 提供 2 个 128 位输入激活通道、4 个 128 位部分和通道以及 1 个 128 位跨层暂存区通道。当 `i_cfg_valid` 为高时，模块锁存输入激活存储体数 `i_cfg_ia_banks`（合法取值 1、2 或 4）与顶部跨层暂存区存储体数 `i_cfg_scratch_banks`（8 存储体配置下合法取值 `0..6`），并校验 `i_cfg_ia_banks + i_cfg_scratch_banks + 1 <= p_banks`（固定通道模式下部分和至少保留 1 个物理存储体）。当配置有效、无已记录故障且当前非配置周期时，`i_access_enable` 允许计算通路访问；非法配置、越界访问、同存储体多读或多写以及同地址读写冲突均置位 `o_capacity_fault` 并抑制冲突写入，后续合法重新配置可清除已记录故障。

三类用途的地址映射规则如下：

1. **底部输入激活区（Bank 0 至 `ia_layout_banks - 1`）**：输入激活地址单位为 128 位字。Bank 0 固定归属输入激活且恒不划入暂存区；当 `p_bank_bytes >= 8192` 且仅分配 1 个输入激活存储体时，Bank 0 通过 `g_bank0_split` 按行号最低位拆分为奇偶两个 128 位 × 256 行子存储体（`u_ia_sub_ram`），使 2 路输入激活端口在访问不同奇偶行时能够并行执行；分配 2 块或 4 块时分别按地址低 1 位或低 2 位在连续物理存储体间低位交织。
2. **中部部分和区（Bank `ia_layout_banks` 至 `p_banks - 1 - cfg_scratch_banks`）**：部分和通道地址单位为 512 位行号，4 个通道分别对应目标物理存储体内的 4 个 128 位 × 128 行并行子段（`Chunk 0..3`），单周期提供 512 位部分和读写带宽。
3. **顶部跨层暂存区（Bank `p_banks - cfg_scratch_banks` 至 `p_banks - 1`）**：跨层暂存区采用自顶向下映射，12 位 128 位字地址拆解为高 3 位相对存储体号 `sp_rel_bank = addr[11:9]`、中 2 位段号 `sp_chunk = addr[8:7]` 与低 7 位段内行号 `sp_row = addr[6:0]`，物理存储体编号为 `phys_b = (p_banks - 1) - sp_rel_bank`。

以 64 KiB（8 × 8 KiB）配置下 `i_cfg_scratch_banks = 4`、`i_cfg_ia_banks = 2` 为例：Bank 7 至 Bank 4（共 32 KiB）归属跨层暂存区，Bank 3 至 Bank 2（共 16 KiB，256 条 512 位行）归属部分和，Bank 1 至 Bank 0（共 16 KiB，按 `addr[0]` 两路交织）归属输入激活。若同周期发起跨层暂存区字地址 `12'h204`（`sp_rel_bank = 1`、`sp_chunk = 0`、`sp_row = 4`）读请求、部分和行地址 `12'h00C`（`ps_hi = 0`、`row = 12`）四通道读写请求以及输入激活字地址 `12'h00A` 与 `12'h00B` 双口读请求，三路请求分别命中物理 Bank 6、Bank 2 与 Bank 0/1，互不争用并在下一周期同步返回各自读数据。

## 两级先块选后存储体选多路复用瘦身与存储体实现规则

针对 64 KiB 八存储体配置下跨层暂存区读返回端口 `o_sp_rd_data` 的扇出与组合逻辑深度，模块在 `g_sp_rd_return` 中实现两级“先块选后存储体选”（chunk-then-bank）多路复用瘦身，将读返回组合路径逻辑级数收敛至不超过 7 级：

- **分片复制选择寄存器**：将 128 位输出 `o_sp_rd_data` 划分为 `p_sp_ret_slices = 4` 个 32 位切片（`p_sp_slice_bits = 32`），每个切片独立寄存一份 2 位段选信号 `sp_rd_chunk_q` 与 3 位物理存储体选择信号 `sp_rd_phys_bank_q`，并附加 `(* equivalent_register_removal = "no", max_fanout = 64 *)` 综合属性以控制扇出。
- **第一级块内选择（`g_sp_chunk_mux`）**：对物理存储体 `sb_r = 1..7`，每个切片先按 `sp_rd_chunk_q` 从该存储体内的 4 个子段输出中选出 32 位切片 `sp_bank_slice_rd[sb_r]`，Bank 0 对应槽位固定置零（`sp_bank_slice_rd[0] = 32'd0`）。
- **第二级存储体选择**：每个切片再按 `sp_rd_phys_bank_q` 从 8 路 32 位切片中选出最终 32 位结果，四片并行组成 128 位 `o_sp_rd_data`。
- **译码与比较辅助优化**：模块同时采用预译码寄存器 `ps_rel_valid_q`、独热布局标志 `ia_layout_1_q` / `ia_layout_2_q` / `ia_layout_4_q`、3 位分段并行相等比较（`g_ia_row_compare`、`g_ps_addr_eq_chunk`）以及两级 LUT6 范围检查（`g_ps_range_8`），协同压缩地址仲裁与故障检测组合深度。
- **统一存储体例化规则**：模块内全部存储阵列（Bank 0 奇偶子体 `u_ia_sub_ram`、整块存储体 `u_ia_ram` 以及各通道子段 `u_ram`）均直接例化 `regfile`，遵循全库“不强制指定 `ram_style` 或 `p_ram_style`”原则，由综合工具依据同步读写结构自动推断 FPGA `RAMB36E1` 或 ASIC SRAM 宏。`p_shared_write_stage`、`p_ia_nonempty_writes` 与 `p_paired_ia_ports` 分别控制共享写数据预选、非空写掩码假设及配对输入端口布局。

## 读写时序示例

![固定通道存储 IA 写入及读取时序](../figures/buffers/channel-ram-read.png)

示例假定复位已释放、地址 `A` 位于有效范围、其他请求均无效。配置一个输入激活存储体后，以全字节掩码写入 `D`，随后读取 `A` 并在下一时钟周期同步返回数据。图源：[JSON5](../figures/buffers/channel-ram-read.json5)，[SVG](../figures/buffers/channel-ram-read.svg)，[离线 HTML](../figures/buffers/channel-ram-read.html)。

## 参数与端口列表

参数默认值：`p_shared_write_stage = 1'b0`、`p_ia_nonempty_writes = 1'b0`、`p_paired_ia_ports = 1'b0`、`p_allow_inactive_return_updates = 1'b0`、`p_bank_bytes = 8192`、`p_total_bytes = 65536`、`p_addr_width = $clog2(p_total_bytes/16)`（默认 12）、`p_bank_count_width = $clog2(p_total_bytes/p_bank_bytes+1)`（默认 4）。

| 端口 | 方向 | 声明宽度 | 含义 |
| --- | --- | --- | --- |
| `clk` | 输入 | 1 | 工作时钟。 |
| `rst_n` | 输入 | 1 | 低有效复位。 |
| `i_access_enable` | 输入 | 1 | 允许当前计算通路访问共享存储。 |
| `i_cfg_valid` | 输入 | 1 | 接收本次共享存储空间分配配置。 |
| `i_cfg_ia_banks` | 输入 | `[p_bank_count_width-1:0]` | 分配给输入激活的物理存储体数量。 |
| `i_cfg_scratch_banks` | 输入 | `[p_bank_count_width-1:0]` | 分配给顶部跨层暂存区的物理存储体数量；默认 `'0`。 |
| `o_capacity_fault` | 输出 | 1 | 存储分配非法、访问越界或端口冲突故障。 |
| `i_ia_read_en` | 输入 | `[1:0]` | 两个输入激活通道的读使能。 |
| `i_ia_write_en` | 输入 | `[1:0]` | 两个输入激活通道的写使能。 |
| `i_ia_read_addr` | 输入 | `[p_addr_width-1:0] [2]` | 两个输入激活通道的 128 位字读地址。 |
| `i_ia_write_addr` | 输入 | `[p_addr_width-1:0] [2]` | 两个输入激活通道的 128 位字写地址。 |
| `o_ia_read_data` | 输出 | `[127:0] [2]` | 两个输入激活通道同步返回的 128 位数据。 |
| `i_ia_write_data` | 输入 | `[127:0] [2]` | 两个输入激活通道的 128 位写数据。 |
| `i_ia_shared_write_data` | 输入 | `[127:0]` | 预选共享物理存储块写数据。 |
| `i_ia_write_mask` | 输入 | `[15:0] [2]` | 两个输入激活通道的 16 位逐字节写掩码。 |
| `i_ps_read_en` | 输入 | `[3:0]` | 四个部分和通道的读使能。 |
| `i_ps_write_en` | 输入 | `[3:0]` | 四个部分和通道的写使能。 |
| `i_ps_read_addr` | 输入 | `[p_addr_width-1:0] [4]` | 四个部分和通道的 512 位行读地址。 |
| `i_ps_write_addr` | 输入 | `[p_addr_width-1:0] [4]` | 四个部分和通道的 512 位行写地址。 |
| `o_ps_read_data` | 输出 | `[127:0] [4]` | 四个部分和通道同步返回的 128 位数据。 |
| `i_ps_write_data` | 输入 | `[127:0] [4]` | 四个部分和通道的 128 位写数据。 |
| `i_sp_rd_en` | 输入 | 1 | 跨层暂存区 128 位同步读使能；默认 `1'b0`。 |
| `i_sp_rd_addr` | 输入 | `[p_addr_width-1:0]` | 跨层暂存区 128 位字读地址；默认 `'0`。 |
| `o_sp_rd_data` | 输出 | `[127:0]` | 跨层暂存区经两级多路复用同步返回的 128 位数据。 |
| `i_sp_wr_en` | 输入 | 1 | 跨层暂存区 128 位写使能；默认 `1'b0`。 |
| `i_sp_wr_addr` | 输入 | `[p_addr_width-1:0]` | 跨层暂存区 128 位字写地址；默认 `'0`。 |
| `i_sp_wr_data` | 输入 | `[127:0]` | 跨层暂存区 128 位写数据；默认 `128'd0`。 |
| `i_sp_wr_mask` | 输入 | `[15:0]` | 跨层暂存区 16 位逐字节写掩码；默认 `16'd0`。 |
