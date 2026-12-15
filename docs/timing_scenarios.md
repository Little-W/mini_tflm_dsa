# 典型时序场景解析

本文档基于寄存器传输级（RTL）源代码，对神经处理单元（NPU）四个端到端典型工作场景的逐拍时序进行解析。文中所有信号名称、状态编码、流水级数与握手约束均与对应 SystemVerilog 源文件保持一致，用于指导系统集成、时序调试、硬件验证与性能分析。

## 一、Plan C 命令预取 FIFO 与零气泡发射时序

### 1.1 涉及模块与六态结构

Plan C 命令流预取与零气泡发射链路涉及三个顶层控制模块：

- `rtl/axi_top/npu_cmd_fetcher.sv`：硬件命令流预取器，内置六态主控状态机（`ST_IDLE = 3'd0`、`ST_WAIT_NPU = 3'd1`、`ST_AR_PREP = 3'd2`、`ST_AR_REQ = 3'd3`、`ST_R_DATA = 3'd4` 与 `ST_EXEC = 3'd5`）以及 64 项 64 位分布式 RAM 命令队列（`fifo_mem[0:63]`，消耗 0 个块存储器 BRAM，支持异步读出以实现每周期发射 1 条命令）。该模块支持四类 64 位命令操作码 `cmd_op = cmd_word[63:62]`：`CMD_WRITE_REG (2'b00)`、`CMD_WAIT_IDLE (2'b01)`、`CMD_END (2'b10)` 与用于向后兼容的 `CMD_BURST_NEXT (2'b11)`（解析为 1 周期空操作跳过）。单次 AXI 突发上限由参数 `MAX_BURST_CMDS` 限定（64 位总线为 64 条，32 位总线为 32 条）。
- `rtl/axi_top/npu_axil_reg_if.sv`：AXI-Lite 寄存器接口与共享存储分区控制逻辑，定义动态重分区寄存器 `REG_SHARED_SCRATCH_BANKS`（字索引 `7'h46`，字节偏移 `0x118`）、只读容量回读寄存器 `REG_SHARED_SCRATCH_BYTES`（字索引 `7'h47`，字节偏移 `0x11C`）以及任务启动控制寄存器 `NPU_REG_CTRL`（字索引 `7'h00`，字节偏移 `0x000`）。
- `rtl/axi_top/npu_axil_top.sv`：顶层总线复用与路由集成模块，在取指器拉高 `o_axi_active`（即 `cmd_axi_active`）期间将内部 AXI 读通道 `int_m_axi_ar*` 与 `int_m_axi_r*` 切换至取指器，并在启动过渡拍通过 `i_npu_start_pending` 保护总线归属权交接。

![Plan C 命令预取 FIFO 与零气泡发射结构](figures/timing_plan_c_cmd_fifo.png)

可编辑图源：[timing_plan_c_cmd_fifo.drawio](figures/timing_plan_c_cmd_fifo.drawio)。

![Plan C 命令预取 FIFO 缓存与零气泡发射时序](figures/wave_plan_c_cmd_prefetch.png)

可编辑图源：[WaveJSON 源文件](figures/wave_plan_c_cmd_prefetch.json5) · [SVG](figures/wave_plan_c_cmd_prefetch.svg)。

### 1.2 64 位命令字十六进制编码与译码实例

在 `npu_cmd_fetcher.sv` 中，64 位命令字 `cmd_word[63:0]` 按高 2 位操作码 `cmd_op = cmd_word[63:62]`、18 位保留位 `cmd_word[61:44]`（置 `0`）、12 位字节偏移 `cmd_offset = cmd_word[43:32]` 与低 32 位写数据 `cmd_data = cmd_word[31:0]` 拆分。组合逻辑通过 `cmd_in_range = (cmd_offset[11:9] == 3'b000)` 校验偏移地址位于合法 512 字节寄存器窗口内，并提取字索引 `o_reg_wr_idx = cmd_offset[8:2]`。以下表格对应 1.3 节中起始地址为 `0x8000_0100` 的单次 6 拍 AXI 突发（包含第 0 层启动命令与第 1 层预取命令）：

| 内存地址 | 指令含义 | 64 位十六进制编码 | `cmd_op` / 字索引 | 硬件译码与 Plan C 分支行为 |
| :--- | :--- | :--- | :--- | :--- |
| `0x8000_0100` | L0 写 `0x118` 划出 4 块片上共享暂存区（Scratchpad） | `0x0000_0118_0000_0004` | `2'b00` / `7'h46` | `T4` 处于 `ST_R_DATA` 且 `wait_npu_after_burst_q = 0`，直通执行 `o_reg_wr_valid = 1`，更新 `cfg_shared_scratch_banks_q <= 5'd4` |
| `0x8000_0108` | L0 写 `0x000` 启动卷积任务 | `0x0000_0000_0000_0455` | `2'b00` / `7'h00` | `T5` 判定 `cmd_is_start = 1`，直通发射触发 L0 计算，同时置位 `wait_npu_after_burst_q <= 1'b1` 与 `check_npu_err_q <= 1'b1` |
| `0x8000_0110` | L1 写 `0x020` 配置输入基址 | `0x0000_0020_F000_0000` | `2'b00` / `7'h08` | `T6` 因 `wait_npu_after_burst_q = 1`，组合置位 `r_push_fifo = 1`，该命令不执行而是写入 `fifo_mem[0]` |
| `0x8000_0118` | L1 写 `0x024` 配置权重基址 | `0x0000_0024_8008_0000` | `2'b00` / `7'h09` | `T7` 继续按 `r_push_fifo = 1` 写入 `fifo_mem[1]`，`fifo_cnt_q` 增至 `2` |
| `0x8000_0120` | L1 写 `0x000` 启动下一层卷积 | `0x0000_0000_0000_0455` | `2'b00` / `7'h00` | `T8` 写入 `fifo_mem[2]`，`fifo_cnt_q` 增至 `3` |
| `0x8000_0128` | 命令流结束 `CMD_END` | `0x8000_0000_0000_0000` | `2'b10` / 忽略 | `T9` 伴随 `m_axi_rlast = 1` 写入 `fifo_mem[3]`（`fifo_cnt_q = 4`），次拍退出 `ST_R_DATA` 返回 `ST_WAIT_NPU` |

### 1.3 逐拍时序阶段表

以 64 位 AXI4 总线（`BUS_WIDTH = 64`）、命令流基址 `0x8000_0100`、总命令数 `i_cmd_count = 6` 为例，逐拍状态演进如下：

| 周期阶段 | `state_q` | 关键总线与队列信号 | 内部寄存器与控制动作 |
| :--- | :--- | :--- | :--- |
| `T0` | `ST_IDLE` | `i_start_pulse = 1`，`i_base_addr = 32'h8000_0100`，`i_cmd_count = 16'd6` | 锁存 `addr_q <= 32'h8000_0100`、`rem_q <= 16'd6`，清零 FIFO 读写指针与错误标志，次拍进入 `ST_WAIT_NPU` |
| `T1` | `ST_WAIT_NPU` | `npu_ready_for_fetch = 1`，`fifo_empty = 1`，`rem_q = 6` | 队列为空且存在未取命令，次拍进入 `ST_AR_PREP` |
| `T2` | `ST_AR_PREP` | 计算 `eff_burst_cmds = min(rem_cap_cmds, max_4kb_cmds, MAX_BURST_CMDS) = 6` | 锁存 `burst_cmds_q <= 7'd6`，清零 `wait_npu_after_burst_q` 与 `bus_err_q`，次拍进入 `ST_AR_REQ` |
| `T3` | `ST_AR_REQ` | `o_axi_active = 1`，`m_axi_arvalid = 1`，`m_axi_araddr = 32'h8000_0100`，`m_axi_arlen = 8'd5` | 顶层将读总线切换至取指器；`m_axi_arready = 1` 握手后推进 `addr_q <= 32'h8000_0130`、`rem_q <= 0`，次拍进入 `ST_R_DATA` |
| `T4` | `ST_R_DATA`（第 1 拍） | `m_axi_rvalid = 1`，`cmd_word = 0x0000_0118_0000_0004`，`r_exec_ok = 1` | 直通发射寄存器写 `o_reg_wr_valid = 1`、`o_reg_wr_idx = 7'h46`，完成 4 块片上共享暂存区（Scratchpad）分区配置 |
| `T5` | `ST_R_DATA`（第 2 拍） | `m_axi_rvalid = 1`，`cmd_word = 0x0000_0000_0000_0455`，`cmd_is_start = 1` | 直通发射 L0 启动命令；同拍锁存 `wait_npu_after_burst_q <= 1'b1`、`check_npu_err_q <= 1'b1`，触发 L0 开始计算（`npu_busy = 1`） |
| `T6..T8` | `ST_R_DATA`（第 3..5 拍） | `m_axi_rvalid = 1`，`r_exec_ok = 0`，`r_push_fifo = 1` | 同突发内属于 L1 的 3 条寄存器写命令依次写入 `fifo_mem[0..2]`，写指针递增，`fifo_cnt_q` 由 `0` 增至 `3` |
| `T9` | `ST_R_DATA`（第 6 拍） | `m_axi_rvalid = 1`，`m_axi_rlast = 1`，`r_push_fifo = 1` | 将 `CMD_END` 写入 `fifo_mem[3]`（`fifo_cnt_q = 4`）；因 `wait_npu_after_burst_q = 1` 且突发结束，次拍转入 `ST_WAIT_NPU` 并拉低 `o_axi_active = 0`，释放读总线 |
| `T10` | `ST_WAIT_NPU` | `npu_ready_for_fetch = 1`（L0 计算完成），`fifo_empty = 0`，`i_npu_last_err = 2'b00` | 检测到 FIFO 非空且前层无错，跳过 `ST_AR_PREP`/`ST_AR_REQ`/`ST_R_DATA`，次拍直接转入 `ST_EXEC` |
| `T11..T13` | `ST_EXEC` | `o_axi_active = 0`，`o_reg_wr_valid = 1`，连续 3 拍按 `7'h08`、`7'h09`、`7'h00` 发射 L1 配置与启动命令 | 以每周期 1 条命令的速率实现零 AXI 气泡发射；`T13` 检测到 L1 的 `cmd_is_start = 1` 后出队并将 `fifo_cnt_q` 减至 `1`，次拍返回 `ST_WAIT_NPU` 等待 L1 执行完成 |

### 1.4 握手约束与全局写反压传播

1. **4KB 边界裁切与队列空余约束**：在 `ST_AR_PREP` 阶段，取指器同时检查当前地址到下一个 4KB 边界的剩余命令数 `cmds_to_4kb`、剩余总命令数 `rem_q`、单突发上限 `MAX_BURST_CMDS` 以及 FIFO 空余容量 `FIFO_DEPTH - fifo_cnt_q`，取最小值作为 `eff_burst_cmds`，确保突发既不跨越 4KB 边界也不会溢出 64 项命令队列。
2. **总线归属权交接与错误恢复**：`o_axi_active` 仅在 `ST_AR_REQ` 与 `ST_R_DATA` 为高电平；`ST_EXEC` 期间不占用 AXI 读通道。配置非法（`i_cmd_count == 0` 或 `i_base_addr[2:0] != 3'b000`）单拍上报 `ERR_BAD_CFG (2'b11)`；读突发出现 `m_axi_rresp != 2'b00` 时屏蔽后续执行并消费至 `m_axi_rlast` 后上报 `ERR_AXI_BUS (2'b10)`；等待阶段采样到 `i_npu_last_err != 2'b00` 时立即终止并返回 `ERR_NPU_TASK (2'b01)`。
3. **外部 AXI 写反压七级逐级传播**：当外部存储器拉低 `m_ext_axi_awready` 或 `m_ext_axi_wready` 时，反压沿写回链路逐级向上传递，在不丢数的前提下冻结任务完成并阻塞命令流预取。

![命令流提取状态机与全局反压数据流](figures/cmd_fetcher_backpressure_flow.png)

| 传播层级 | 模块实例 | 触发输入条件 | 内部缓冲与反压响应 | 向上游输出信号 |
| :--- | :--- | :--- | :--- | :--- |
| 第 1 级 | `npu_local_sram_router` | `m_ext_axi_awready = 0` 或 `m_ext_axi_wready = 0` | 8 深度按序写队列逐步填满（`wr_q_full = 1`） | 拉低 `s_axi_awready = 0`、`s_axi_wready = 0` |
| 第 2 级 | `axi_dual_block_dma` + `axi_block_dma_arbiter` | `int_m_axi_awready = 0` / `int_m_axi_wready = 0` | 2 项写数据寄存缓冲 `u_write_data_buffer` 填满，保持 `wr_dma_busy = 1` | 拉低 `wr_src_wready = 0`，仲裁器输出 `oa_src_wready = 0` |
| 第 3 级 | `oa_writer` | `dma_src_wready = 0`、`dma_busy = 1` | 在 `S_WRITE` 状态暂停输出节拍推进，维持 `o_vce_idle = 0` | 拉低 `output_ready = 0`（即 `fuse_out_ready = 0`） |
| 第 4 级 | `npu_fusion_add` | `i_out_ready = 0` | 在 `ST_OUT` 暂停递增 `out_beat_q`，保持 `fuse_hold_fetch_q = 1` | 拉低 `o_in_ready = 0` 并维持 `o_fuse_hold_fetch = 1` |
| 第 5 级 | `requant_to_oa_packer` + `vec_requant` | `pk_out_ready = 0` 或 `fuse_hold_fetch = 1` | 打包器 1 项 `skid_valid_q` 满后拉低 `rq_out_ready`；`vec_requant` 冻结 7 级流水并用输入 `skid_valid_q` 吸收同步读响应 | 停止拉高 `o_fetch_req = 0` |
| 第 6 级 | `ps_result_ring_bridge` + `npu_matrix_engine` | `i_fetch_req = 0` | 共享部分和环形结果池水位触顶，拉低 `o_group_ready = 0`，暂停派发新分块 | 维持 `o_ctrl_sa_ready = 0`、`o_controller_done_valid = 0` |
| 第 7 级 | `npu_axil_reg_if` + `npu_cmd_fetcher` | `npu_done_valid = 0`、`npu_sa_ready = 0` | 保持 `npu_busy_q = 1`；取指器在 `ST_WAIT_NPU` 维持 `npu_ready_for_fetch = 0` | 保持 `o_axi_active = 0`，暂停后续层发射 |

## 二、0xF000_0000 本地 SRAM 快速通路、路由器切旁路与缓存命中时序

### 2.1 涉及模块与双通路机制

片上共享暂存区（Scratchpad）地址窗口固定起始于 `LOCAL_BASE_ADDR = 32'hF000_0000`，动态有效范围由 `REG_SHARED_SCRATCH_BANKS` 换算的字节数 `eff_sram_bytes` 决定。围绕该地址窗口与外部 DRAM 缓存读访问，硬件提供三条协同通路：

1. **卷积展开前端 128 位本地 SRAM 快速通路（`conv_im2col_frontend.sv` + `npu_top.sv`）**：当任务配置满足 `i_sp_fast_bytes != 0`、`input_base[31:16] == 16'hF000` 且 `[input_base, input_base + input_bytes)` 完整落入 `i_sp_fast_bytes` 区间时，前端锁存 `sp_fast_en_q = 1`。在 `ST_STREAM` 阶段，非填充像素拍直接从 S0 级发起 128 位片上直读 `o_sp_fast_rd_en = 1`、`o_sp_fast_rd_addr = {4'd0, sp_s0_addr16[15:4]}`，完全绕过 S1 级缓存查找与 AXI 读回填。在 `npu_top.sv` 中，外部路由器端口 `i_sp_rd_en` 享有严格优先权（`fe_sp_fast_rd_gnt = !i_sp_rd_en`），路由器读响应受 `sp_ext_r1_q` 与 `sp_ext_hold_q` 保护；快速通路获准读取后经 1 个周期同步读回 128 位数据（`sp_r1_valid_q = 1`），按 `sp_r1_lane_q` 切出 64 位字或暂存至 8 深度响应队列 `sp_rsp_fifo_q`。
2. **本地 SRAM 路由器切旁路寄存读写通路（`npu_local_sram_router.sv`）**：路由器内部锁存动态范围寄存器（`local_en_q`、`local_full_64k_q`、`local_limit_bytes_q`、`local_end_addr_q`），采用拆分 8 位与 16 位比较器判定地址命中。为了在 120 MHz 下收敛布线时序，路由器切断了 `ar_fire -> o_sp_rd_*` 与 `aw_fire -> o_sp_wr_*` 的组合直通旁路：读地址握手先入队 8 深度读队列 `rd_q_*`，次拍由队头 `sram_use_head` 驱动 `o_sp_rd_en`，第 3 拍输出 `s_axi_rvalid`；写地址握手先入队 8 深度写队列 `wr_q_*`，次拍 `wr_w_has_entry = 1` 驱动 `o_sp_wr_en` 写入，再下一拍返回 `s_axi_bvalid`。
3. **外部 DRAM 窗口缓存命中通路（`conv_im2col_frontend.sv` + `conv_im2col_cache`）**：当特征图位于外部存储器（例如 `0x8000_0000`）时，`sp_fast_en_q = 0`。像素地址经 S0 级进入 S1 级发起 `cache_req_valid`，命中 2 路组相联 128 组 16 字节行缓存时直接返回 `cache_rsp_valid`（无需发起 AXI `m_axi_arvalid`），并在 S2 级与元数据队列 `meta_head` 对齐，维持每周期 1 拍 64 位输出。

![0xF000_0000 本地 SRAM 128 位快速通路、路由器切旁路读写与外部缓存命中时序](figures/wave_sram_fastpath_cache_hit.png)

可编辑图源：[WaveJSON 源文件](figures/wave_sram_fastpath_cache_hit.json5) · [SVG](figures/wave_sram_fastpath_cache_hit.svg)。

![片上存储路由三路并发与反向重叠校验时序](figures/timing_sram_router_overlap.png)

### 2.2 逐拍时序阶段表

下表依次给出 `T1..T5`（本地 SRAM 快速通路与路由器切旁路并发抢占）、`T7..T11`（外部 `0x8000_0000` 缓存命中零 AXI 读）以及 `V0..V6`（`vector_config_check` 反向重叠与越界保护）的逐拍行为：

| 周期阶段 | 涉及模块与地址示例 | 关键信号与握手事件 | 硬件动作与时序结果 |
| :--- | :--- | :--- | :--- |
| `T1` | `conv_im2col_frontend`（`0xF000_0000`）；`npu_local_sram_router`（`0xF000_0040`） | `sp_fast_en_q = 1`，`o_sp_fast_rd_en = 1`，`o_sp_fast_rd_addr = 16'h000`；同拍路由器 `s_axi_arvalid = 1`、`s_axi_araddr = 32'hF000_0040` | 路由器读地址入队 `rd_q` 而不产生组合旁路（`o_sp_rd_en = 0`）；`npu_top` 向快速通路授予 `fe_sp_fast_rd_gnt = 1`，当拍读取 `0xF000_0000` 所在 128 位字 |
| `T2` | `npu_local_sram_router`（读出 + 写 `0xF000_0080`）；`conv_im2col_frontend` | 路由器队头驱动 `o_sp_rd_en = 1`（读 `0xF000_0040`）并接收 `s_axi_awvalid/wvalid = 1`（写 `0xF000_0080`）；快速通路 `o_sp_fast_rd_addr = 16'h001` | 路由器读端口抢占片上 SRAM 1 拍，使 `fe_sp_fast_rd_gnt = 0`，快速通路保持地址 `0x001` 等待 1 拍；同时快速通路在 `T1` 发起的读数据返回（`sp_r1_valid_q = 1`），切出 64 位字输出 `out_wr_valid = 1` |
| `T3` | `npu_local_sram_router`；`conv_im2col_frontend` | 路由器输出 `s_axi_rvalid = 1`（返回 `0xF000_0040` 数据）并驱动 `o_sp_wr_en = 1`（写入 `0xF000_0080`）；快速通路重获 `fe_sp_fast_rd_gnt = 1` | 路由器完成切旁路 2 拍读返回与次拍写提交；由于 `ia_ps_shared_ram` 具备独立 1R1W 端口，快速通路 `0x001` 读与路由器 `0x008` 写同拍零冲突执行 |
| `T4` | `npu_local_sram_router`；`conv_im2col_frontend` | 路由器返回 `s_axi_bvalid = 1`、`s_axi_bresp = 2'b00`；快速通路 `sp_r1_valid_q = 1`、`out_wr_valid = 1` | 路由器完成本地写响应；快速通路输出第 2 拍 64 位展开像素数据 |
| `T7..T11` | `conv_im2col_frontend`（`0x8000_0000`） | `sp_fast_en_q = 0`；`T8` 拉高 `cache_req_valid = 1`，`T9` 命中 `cache_hit = 1`，`T10..T11` 连续输出 `cache_rsp_valid = 1`、`out_wr_valid = 1` | 全程 `m_axi_arvalid = 0`，外部 DRAM 地址在 2 路 128 组缓存命中后直接供数，不产生任何片外总线事务 |
| `V0..V4` | `vector_config_check`（`IDLE -> RANGE_COMPARE`） | 依次完成 `CALCULATE/CAPTURE` 乘法计算、`FIELDS` 字段校验、`RANGE_SELECT` 低 8 位预加、`RANGE_ADD` 33 位终址与偏移差 `range_delta_q` 计算以及 `RANGE_COMPARE` 重叠判定 | 对于池化与深度卷积等空间算子，放行满足 `output_base <= input_base` 且 `input_base - output_base >= safe_margin_bytes_q` 的 Zero-WAR 反向重叠；一旦越界或违反安全余量，立即置位 `error_int <= 1` |
| `V5..V6` | `vector_engine_control`（`CHECK_WAIT -> FAILED`） | `config_check_done = 1`、`config_check_error = 1`，锁存 `o_error <= 2'b01` 并拉高 `o_done_valid = 1` | 在启动任何片上或片外写事务前拒绝非法配置，待 `i_done_ready = 1` 握手后返回 `IDLE` |

### 2.3 混合保序与三路物理隔离约束

1. **片上与片外混合事务保序**：`npu_local_sram_router` 通过独立的 8 项环形队列 `rd_q_local` 与 `wr_q_local` 记录每笔在途 AXI 事务归属。当队头为外部事务时，本地读响应保持等待直至外部 `m_ext_axi_rlast` 握手完成；同理，本地写响应仅在队头为本地写且 `wr_local_b_cnt_q != 0` 时返回，维持单 ID AXI4 严格按序语义。
2. **共享存储池物理隔离**：在 `ia_ps_shared_ram` 中，片上共享暂存区占用的顶部物理存储体（满足 `p_banks - 1 - sb < cfg_scratch_banks`）由 `bank_is_scratch[sb]` 完全切换至 `sp_rd_*`/`sp_wr_*` 端口，输入激活（IA）与部分和（PS）区域越界检测上限自动收缩至 `avail_banks = p_banks - cfg_scratch_banks`。若发生同块访问冲突或同址读写冲突，模块立即在末端抑制写使能并锁存 `capacity_fault = 1`。

## 三、F1-A 写回残差融合流水线与背压时序

### 3.1 涉及模块与流水级划分

F1-A 写回残差融合链路集成在 `rtl/npu/top/npu_output_pipeline.sv` 内部，将卷积输出重量化与定点残差加法（`ADD_S8`）合并在单次写回过程中完成，串联五个子模块：

1. `rtl/npu/writeback/ps_result_ring_bridge.sv`：统一结果池桥接器，向重量化模块提供主动窄拉取接口（`o_fetch_avail`、`i_fetch_req`、`o_fetch_grant`、`o_fetch_rsp_valid`、`o_fetch_rsp_data`），在 `o_fetch_grant` 之后经过 1 周期同步 SRAM 读取输出寄存后的 `o_fetch_rsp_valid`。
2. `rtl/npu/writeback/requant/vec_requant.sv`：主动窄拉取重量化引擎，配备 2 项全寄存输入缓冲（`in_buf_valid_q` 与 `skid_valid_q`）以及固定 7 级计算流水线（`p_stages = requant_pkg::REQUANT_LATENCY = 7`，由 `pipe_valid_q[6:0]` 追踪）。在残差融合阶段，端口 `i_vec_add_en` 与 `i_vec_add_valid` 由 `npu_fusion_add` 分时复用。
3. `rtl/npu/writeback/requant_to_oa_packer.sv`：单拍数据打包模块，内部包含主输出寄存器（`out_valid_q`）与 1 项输出滑移缓冲（`skid_valid_q`），向上游输出的 `o_in_ready` 仅取决于 `!skid_valid_q`，切断组合反压环路。
4. `rtl/npu/writeback/npu_fusion_add.sv`：残差融合控制器，包含五态主状态机（`ST_WAIT_TILE`、`ST_COLLECT`、`ST_COMPUTE`、`ST_DRAIN`、`ST_OUT`）与并行残差预取状态机（`RD_IDLE`、`RD_REQ`、`RD_WAIT`、`RD_DONE`），配备 32 项 64 位分块缓冲 `buf_a_lo/buf_a_hi`、`buf_b_lo/buf_b_hi`、`buf_mask` 以及 8 项 32 位中间累加器 `buf_acc[p_compute_lanes][0:7]`。当 `i_fuse_add_en = 0` 或处于向量模式时，模块进入 0 周期组合旁路模式。
5. `rtl/npu/writeback/oa_writer.sv`：输出激活写回控制器，包含五态状态机（`S_IDLE`、`S_REQ`、`S_START`、`S_WRITE`、`S_DONE`），在分块启动前向 `npu_fusion_add` 提供 `o_fuse_tile_ready`、`o_fuse_tile_offset`、`o_fuse_row_stride`、`o_fuse_tile_rows` 与 `o_fuse_beats_per_row`。

![F1-A 写回融合流水线与残差读取对齐时序](figures/timing_f1a_fusion_pipeline.png)

![F1-A 写回残差融合流水线与 vec_requant 三阶段分时复用时序](figures/wave_f1a_fusion_pipeline.png)

可编辑图源：[WaveJSON 源文件](figures/wave_f1a_fusion_pipeline.json5) · [SVG](figures/wave_f1a_fusion_pipeline.svg)。

### 3.2 逐拍时序阶段表

以 `fuse_active = 1`、64 位总线、4 通道量化（`p_compute_lanes = 4`）、输出基址 `cfg_dst_base = 32'h8010_0000`、残差基址 `i_fuse_rhs_base = 32'h8020_0000`、当前分块偏移 `i_tile_offset = 32'h0000_0400` 为例，单分块 Tile T 的逐拍时序如下：

| 周期阶段 | 主模块状态 | 关键信号与地址事件 | 数据通路与对齐动作 |
| :--- | :--- | :--- | :--- |
| `T0` | `oa_writer: S_IDLE`；`npu_fusion_add: ST_WAIT_TILE / RD_IDLE` | `o_fuse_tile_ready = 1`，`i_tile_offset = 32'h0000_0400` | `npu_fusion_add` 锁存分块拍数 `total_beats_q`、子批数与合并标志 `rd_coalesce_q`，计算残差读取首址 `rd_base_addr_q <= 32'h8020_0400`；主状态转入 `ST_COLLECT`，读状态转入 `RD_REQ` |
| `T1` | `npu_fusion_add: ST_COLLECT / RD_REQ`；`ps_result_ring_bridge` | `o_dw_rd_req = 1`、`i_dw_rd_granted = 1` 触发 `o_dw_rd_start = 1`；同时 `vec_requant` 发起 `o_fetch_req = 1` | 残差 B 通过空闲的 `dw_rd` 读 DMA 通道从 `0x8020_0400` 发起读取并进入 `RD_WAIT`；`ps_result_ring_bridge` 返回 `o_fetch_grant = 1` 并读取共享 PS SRAM |
| `T2..Tc` | `vec_requant` 7 级流水 -> `requant_to_oa_packer` -> `ST_COLLECT` | `i_in_valid = 1` 收集卷积量化结果 A 至 `buf_a_lo/buf_a_hi`；并行接收 `i_dw_rd_raw_valid` 写入残差 B 至 `buf_b_lo/buf_b_hi`，末拍拉高 `i_dw_rd_done = 1` 进入 `RD_DONE` | 当 Tile T 最后一拍拉取信号 `i_tile_fetch_last = 1` 到达时，置位 `fuse_hold_fetch_q <= 1'b1`，经 `o_fuse_hold_fetch` 屏蔽 `vec_requant.i_fetch_avail`，阻断 Tile T+1 提前进入重量化流水线 |
| `Tc+1` | `npu_fusion_add: ST_COLLECT -> ST_COMPUTE` | `collect_full && (st_rd_q == RD_DONE) && !i_rq_pipe_busy` | 确认 A 分块收齐、残差 B 读取结束且 `vec_requant` 7 级流水全部排空后进入 `ST_COMPUTE`，同时复位 `st_rd_q <= RD_IDLE` |
| `Tc+2..Td` | `npu_fusion_add: ST_COMPUTE` | `o_vec_add_en = 1`、`o_vec_add_valid = 1`，按子批 `sb_q`、三阶段 `phase_q = 0, 1, 2` 与 8 槽位 `slot_q = 0..7` 驱动 `vec_requant` | 每 8 组（32 字节）执行三轮分时复用：`phase 0` 缩放 `a + in1_zp` 并写 `buf_acc`（`pipe_vld_q[6]` 对齐），`phase 1` 缩放 `b + in2_zp` 并与预读的 `acc_wb_rd_q` 相加回写 `buf_acc`（`pipe_vld_q[6]` 对齐），`phase 2` 缩放累加和、叠加 `out_zp` 并钳位回写至 `buf_a_lo/buf_a_hi`（`pipe_vld_q[7]` 对齐） |
| `Td+1..Td+8` | `npu_fusion_add: ST_DRAIN` | `o_vec_add_valid = 0`，`pipe_vld_q` 逐拍右移清零 | 排空最后 8 拍在途融合流水，待 `pipe_vld_q == 8'd0` 时转入 `ST_OUT` 并清零 `out_beat_q` |
| `Td+9..Te` | `npu_fusion_add: ST_OUT`；`oa_writer: S_REQ -> S_START -> S_WRITE` | `o_out_valid = 1` 触发 `write_oa_req = 1`、`dma_start = 1`，向目标地址 `0x8010_0400` 逐拍发送融合结果 | 末拍（`out_beat_q + 1 >= total_beats_q`）发送完成后，清零 `fuse_hold_fetch_q <= 1'b0` 解除对 `vec_requant` 的冻结并返回 `ST_WAIT_TILE`；`oa_writer` 在 `dma_done` 沿更新下一分块偏移并返回 `S_IDLE` |

### 3.3 互斥屏障与三级解耦背压约束

1. **残差突发合并条件**：当残差行步长等于有效行字节数且分块行数大于 1 时，`npu_fusion_add` 置位 `rd_coalesce_q = 1`，将整块残差合并为单次连续突发读取（`o_dw_rd_rows_to_read = 1`、`o_dw_rd_burst_len_m1 = total_beats_q - 1`），降低 AXI 地址握手开销。
2. **共享运算流水互斥**：两级屏障保证卷积重量化与残差融合共用 `vec_requant` 7 级流水时不发生数据冲突：先由 `i_tile_fetch_last` 触发 `o_fuse_hold_fetch` 暂停后续分块预取，再等待 `i_rq_pipe_busy = 0`（全部输入槽、滑移槽与 7 级流水线均为空）后才拉高 `o_vec_add_en`。
3. **三级解耦背压**：写 DMA 忙时 `oa_writer` 拉低 `output_ready` 暂停 `ST_OUT`；`ST_COLLECT` 满时 `npu_fusion_add` 拉低 `o_in_ready`，`requant_to_oa_packer` 用 1 项 `skid_valid_q` 吸收当拍在途数据后反压 `vec_requant`；`vec_requant` 借由 `pipe_advance = !o_out_valid || i_out_ready` 同步冻结 7 级流水并用输入侧 `skid_valid_q` 吸收已发出的同步 SRAM 读响应。

## 四、动态分区切换与三大加载器并发调度时序

### 4.1 涉及模块与多客户端并发结构

动态片上存储体分配与三大加载器并发供数由以下模块协同完成：

- `rtl/npu/buffers/ia_ps_shared_ram.sv`：1R1W 128 位宽共享物理存储体阵列（总计 64 KiB），依据 `cfg_ia_banks`（合法值 1、2、4）与 `cfg_scratch_banks`（经 `0x118` 写入）划分为低位交织输入激活（IA）区、高位寻址部分和（PS）区与顶部片上共享暂存区（Scratchpad）。
- `rtl/npu/dma/block/axi_block_dma_arbiter.sv`：共享 DMA 仲裁前端，按固定优先级 `C_DW > C_KERNEL > C_QUANT > C_BIAS > C_IA > C_WINDOW` 调度六类读客户端，并独立管理两类写客户端（`dw_wr_req` 与 `oa_req`）。各读客户端配备独立 2 位在途计数 `rd_client_inflight[0..4]`，其中 `C_KERNEL` 允许 2 笔在途描述符以支撑权重双缓冲预取，其余客户端单次至多 1 笔在途，总线总在途读深度上限为 `READ_OUTSTANDING = 4`（卷积窗口模式下线性通道限额为 2）。
- `rtl/npu/dma/block/axi_dual_block_dma.sv`：双路块 DMA 引擎，包含线性块引擎 `u_linear`、2 项寄存缓冲 `u_read_address_buffer` / `u_write_data_buffer`、4KB 拆包与范围保护器 `u_read_guard` / `u_write_guard`（读/写各支持 4 笔在途突发）、4 深度卷积窗口队列 `u_window_queue` 以及图像展开前端 `u_frontend`。
- 三大瘦身加载器：`kernel_loader`（2 逻辑装载槽映射 3 物理存储槽，支持 2 笔在途 DMA 与发送重叠）、`bias_loader`（双逻辑存储体驻留复用，命中时零总线访问）与 `ia_loader`（双分组预取、`prefetch_dyn_descriptor_t` 瘦身描述符与 `ia_candidate_hint` 坐标预解析）。

![动态存储体分区切换与多加载器并发调度时序](figures/wave_partition_loader_concurrency.png)

可编辑图源：[WaveJSON 源文件](figures/wave_partition_loader_concurrency.json5) · [SVG](figures/wave_partition_loader_concurrency.svg)。

### 4.2 动态分区切换与 8 周期外部读延迟掩盖逐拍表

在 64 位 AXI4 外部存储系统（每拍 8 字节，首拍读延迟为 8 个时钟周期）下，单笔阻塞式读取 16 字节突发（2 拍数据）的总线利用率仅为 `2 / (8 + 2) = 20%`。通过 4 笔在途 AR 流水、三大加载器并发排队以及读写全双工重叠，外部 8 周期首拍延迟可完全隐藏在连续传输过程之中。下表展示从 `0x118` 动态划出 4 块 Scratchpad 到四笔并发读突发与写回重叠的逐拍时序：

| 周期阶段 | 涉及模块与通道 | 关键信号与队列状态 | 分区切换与延迟掩盖行为 |
| :--- | :--- | :--- | :--- |
| `T1` | `npu_axil_reg_if` | 写入 `REG_SHARED_SCRATCH_BANKS (0x118) = 4` | `scratch_allocation_valid` 成立，更新 `cfg_shared_scratch_banks_q <= 5'd4`；若原有 IA 块数与新增 Scratchpad 块数之和挤压 PS 最小预留块数 `SHARED_MIN_PS_BANKS`，同拍自动将 `cfg_shared_ia_banks_q` 钳位为 `1`；`npu_local_sram_router` 立即更新 `i_local_sram_bytes` |
| `T2` | `npu_top` -> `ia_ps_shared_ram` | 启动任务拉高 `cfg_valid = 1` | `ia_ps_shared_ram` 在 `cfg_valid` 上升沿锁存新分区，物理存储体划分由 `2 IA / 6 PS / 0 SP` 切换为 `2 IA / 2 PS / 4 SP`（32 KiB 片上共享暂存区） |
| `T4..T5` | `axi_block_dma_arbiter` -> `u_linear`（`C_KERNEL` 槽 0） | `rd_grant_client = C_KERNEL`（K0），`rd_pending_cnt = 1`，`kernel_inflight = 1`，发出第 1 笔 `m_axi_arvalid = 1` | 权重加载器 `kernel_loader_ctrl` 利用 2 位饱和计数器 `issued_sat_q` 连续申请双槽，第 1 笔权重突发进入外部 8 周期首拍读等待窗口 |
| `T6..T7` | `axi_block_dma_arbiter`（`C_KERNEL` 槽 1）+ `oa_writer` | `rd_grant_client = C_KERNEL`（K1），`rd_pending_cnt = 2`，`kernel_inflight = 2`，发出第 2 笔 `m_axi_arvalid = 1`；同拍写通道拉高 `m_axi_awvalid/wvalid = 1` | 权重加载器压满 2 笔在途读以填充双逻辑装载槽；同时独立写通道通过 `u_write_data_buffer` 与 `u_write_guard` 并行执行写回，实现读写全双工零阻塞 |
| `T8..T9` | `axi_block_dma_arbiter`（`C_BIAS`） | 偏置加载器 `bias_loader_buffer` 驻留未命中（`load_block_valid = 0`），仲裁授予 `C_BIAS`，`rd_pending_cnt = 3`，发出第 3 笔 `m_axi_arvalid = 1` | 在 `K0` 读数据尚未返回的等待窗口内，偏置分组读突发顺次入队（若双存储体驻留命中则跳过本次仲裁） |
| `T10..T11` | `axi_block_dma_arbiter`（`C_IA`） | 仲裁授予 `C_IA`，`rd_pending_cnt = 4`，发出第 4 笔 `m_axi_arvalid = 1`；`ia_loader` 置位 `ia_prefetch_act = 1` 同步启动下一组坐标提示 `o_coord_hint_*` | 4 笔在途读请求全部发出，读地址通道在 `K0` 8 周期首拍延迟结束前已压满全部 4 个在途槽位 |
| `T13..T15` | `m_axi_r*` -> `axi_block_dma_arbiter` -> 各加载器 | `m_axi_rvalid = 1` 连续背靠背返回 `K0`、`K1`、`BIAS` 数据拍；`K0` 尾拍 `m_axi_rlast = 1` 使 `rd_pending_cnt` 减至 `3`、`kernel_inflight` 减至 `1` | `K0` 经过 8 周期延迟到达后，`K1`、`BIAS` 与 `IA` 紧随其后零间隔返回，读数据总线维持每拍 64 位连续吞吐；`K0` 释放的在途名额立即由仲裁器补充下一笔分块请求 |

### 4.3 配置排空与总线异常中止约束

1. **配置切换前的排空边界**：在切换新任务配置（`conv_cfg_valid = 1`）前，仲裁器必须满足 `!rd_active && !rd_dma_start_q && rd_grant_client == C_NONE`，且 `axi_dual_block_dma` 内 `configuration_available_q = 1`（`!rd_busy && !rd_done && fe_cfg_ready`），确保所有旧在途读事务与后台预取完全排空后再锁存新的任务与分区参数。
2. **输出反压隔离**：`axi_dual_block_dma` 在图像展开前端输出侧设置主槽 `fe_output_valid` 与第二级滑移槽 `fe_skid_valid`，使 `fe_input_ready = !fe_skid_valid` 成为纯寄存器输出，切断后端合并逻辑到 `conv_im2col_frontend` 的组合反压链。
3. **总线错误中止与协议排空**：当外部返回 `m_axi_rresp[1] = 1` 或 `m_axi_bresp[1] = 1` 时，`response_error_pending` 同拍拉高 `local_abort`，立即封锁全部客户端的新授予请求，并取消尚未交付 `u_dma` 的寄存命令（`rd_dma_cancel = local_abort && rd_dma_start_q`，同步扣减 `rd_pending_count_q` 与对应客户端 `rd_client_inflight`）。已上总线的在途事务继续按 AXI 协议排空，卷积模式下出错读事务不会拉高 `ia_done` 或 `kernel_done`，防止残缺分块触发错误计算。
