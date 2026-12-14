# 典型时序场景解析

本文档基于寄存器传输级（RTL）源代码，对本 NPU 四个关键硬件模块的逐拍（cycle-by-cycle）工作时序进行解析。所有信号名称、状态编码、流水级数与握手约束均与对应 SystemVerilog 源文件保持一致，用于指导系统集成、时序调试、硬件验证与性能分析。

---

## 一、命令流取指与共享存储动态重分区时序

### 1.1 涉及模块与关键信号

本场景涉及三个顶层控制模块：

- `rtl/axi_top/npu_cmd_fetcher.sv`：硬件命令流预取器，包含五态主状态机（`ST_IDLE = 3'd0`、`ST_WAIT_NPU = 3'd1`、`ST_AR_PREP = 3'd2`、`ST_AR_REQ = 3'd3`、`ST_R_DATA = 3'd4`），支持四类 64 位命令操作码 `cmd_op = cmd_word[63:62]`：`CMD_WRITE_REG (2'b00)`、`CMD_WAIT_IDLE (2'b01)`、`CMD_END (2'b10)` 与 `CMD_BURST_NEXT (2'b11)`。
- `rtl/axi_top/npu_axil_reg_if.sv`：AXI-Lite 寄存器接口与共享存储分区控制逻辑，定义动态重分区寄存器 `REG_SHARED_SCRATCH_BANKS`（字索引 `7'h46`，字节偏移 `0x118`）与只读容量回读寄存器 `REG_SHARED_SCRATCH_BYTES`（字索引 `7'h47`，字节偏移 `0x11C`）。
- `rtl/axi_top/npu_axil_top.sv`：顶层总线复用与路由集成模块，通过 `cmd_axi_active`（即 `npu_cmd_fetcher.o_axi_active`）在命令流取指阶段独占内部 AXI 读通道 `int_m_axi_ar*` 与 `int_m_axi_r*`，并将 `cfg_shared_scratch_banks_reg` 与 `cfg_shared_scratch_bytes_reg` 分别送往 `u_npu_top` 与 `u_npu_local_sram_router`。

![命令流取指与共享存储动态重分区时序](figures/timing_cmd_fetcher_repartition.png)

### 1.2 64 位命令字十六进制编码与逐字段译码实例

在 `npu_cmd_fetcher.sv` 中，64 位命令字 `cmd_word[63:0]` 按高 2 位操作码 `cmd_op = cmd_word[63:62]`、18 位保留位 `cmd_word[61:44]`（置 `0`）、12 位字节偏移 `cmd_offset = cmd_word[43:32]` 与低 32 位写数据 `cmd_data = cmd_word[31:0]` 拆分。组合逻辑通过 `cmd_in_range = (cmd_offset[11:9] == 3'b000)` 校验偏移地址位于合法 512 字节寄存器窗口内，并提取 `o_reg_wr_idx = cmd_offset[8:2]`（对应 `cmd_word[40:34]`）。下表对应 1.3 节时序场景中的 5 条典型指令，列出其十六进制编码与逐字段译码行为：

| 序列位置与指令类型 | 64 位十六进制编码 | `[63:62]` `cmd_op` | `[43:32]` `cmd_offset`（区间位 / 字索引） | `[31:0]` `cmd_data` | 硬件译码信号与状态影响 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| 前导 `CMD_BURST_NEXT(N=3)` | `0xC000_0000_0000_0003` | `2'b11` | `12'h000`（忽略） | `32'h0000_0003` | `o_reg_wr_valid = 0`；在 `T4` 锁存 `next_burst_cmds_q <= 8'd3`，决定 `T5` 突发长度为 3 拍 |
| 写 `0x118` 重分区寄存器（4 块即 32 KiB Scratchpad） | `0x0000_0118_0000_0004` | `2'b00` | `12'h118`（`3'b000` / `7'h46`） | `32'h0000_0004` | `cmd_in_range = 1`、`cmd_is_start = 0`；在 `T7` 驱动 `o_reg_wr_valid = 1`、`o_reg_wr_idx = 7'h46`，更新 `cfg_shared_scratch_banks_q <= 5'd4` |
| 写 `NPU_REG_CTRL` 启动卷积（`START \| PER_CHANNEL \| IRQ_ENABLE \| HW_CONV \| RHS_TILE_PACKED`） | `0x0000_0000_0000_0455` | `2'b00` | `12'h000`（`3'b000` / `7'h00`） | `32'h0000_0455` | `cmd_in_range = 1` 且 `cmd_offset[8:2] == 7'h00`、`cmd_data[0] == 1`，判定 `cmd_is_start = 1`；在 `T8` 触发 `calc_start` 与 `npu_busy_q <= 1`，并置位 `wait_npu_after_burst_q` 与 `check_npu_err_q` |
| 显式同步屏障 `CMD_WAIT_IDLE` | `0x4000_0000_0000_0000` | `2'b01` | `12'h000`（忽略） | `32'h0000_0000` | `o_reg_wr_valid = 0`；单独发射时置位 `wait_npu_after_burst_q` 与 `check_npu_err_q`，在 `m_axi_rlast` 拍切入 `ST_WAIT_NPU` 并拉低 `o_axi_active = 0`；若紧跟 `cmd_is_start` 位于同一突发尾拍（`T9`），则因 `wait_npu_after_burst_q = 1` 被屏蔽执行并完成突发排空 |
| 命令流结束 `CMD_END` | `0x8000_0000_0000_0000` | `2'b10` | `12'h000`（忽略） | `32'h0000_0000` | `o_reg_wr_valid = 0`；置位 `end_after_burst_q <= 1` 并屏蔽本突发后续拍，在 `m_axi_rlast` 拍发出单拍 `o_cmd_done_pulse = 1` 并返回 `ST_IDLE` |

### 1.3 逐拍时序阶段表

以 64 位 AXI4 总线（`BUS_WIDTH = 64`）为例，假设命令流依次包含 1.2 节中的 `CMD_BURST_NEXT(N=3)`（`0xC000_0000_0000_0003`）、写 `0x118`（`0x0000_0118_0000_0004`）重分区命令、写 `0x000`（`0x0000_0000_0000_0455`，`cmd_data[0] = 1`）启动命令以及一条 `CMD_WAIT_IDLE`（`0x4000_0000_0000_0000`）屏障命令，逐拍状态演进如下：

| 周期阶段 | `state_q` | 关键控制与总线信号 | 内部寄存器与状态动作 |
| :--- | :--- | :--- | :--- |
| `T0` | `ST_IDLE` | `i_start_pulse = 1`，`i_base_addr[2:0] = 3'b000`，`i_cmd_count > 0` | 锁存 `addr_q <= i_base_addr`、`rem_q <= i_cmd_count`、`next_burst_cmds_q <= 8'd1`，清零错误与标志位，次拍进入 `ST_WAIT_NPU` |
| `T1` | `ST_WAIT_NPU` | `npu_ready_for_fetch = !i_npu_busy && i_npu_sa_ready && i_core_axi_idle && !i_npu_start_pending` | 若 `npu_ready_for_fetch = 1` 且 `rem_q != 0`，次拍进入 `ST_AR_PREP`；否则维持等待 |
| `T2` | `ST_AR_PREP` | 组合计算 `cmds_to_4kb`、`max_4kb_cmds`、`rem_cap_cmds`、`eff_burst_cmds` | 锁存 `burst_cmds_q <= eff_burst_cmds`（首拍为 `1`），复位 `next_burst_cmds_q <= 8'd1`，清零 `wait_npu_after_burst_q` 与 `bus_err_q`，进入 `ST_AR_REQ` |
| `T3` | `ST_AR_REQ` | `o_axi_active = 1`，`m_axi_arvalid = 1`，`m_axi_araddr = addr_q`，`m_axi_arlen = burst_cmds_q - 1`，`m_axi_arsize = 3'b011` | `npu_axil_top` 将 `int_m_axi_ar*`/`r*` 切换至取指器；当 `m_axi_arready = 1` 时更新 `addr_q <= addr_q + (burst_cmds_q << 3)`、`rem_q <= rem_q - burst_cmds_q`，进入 `ST_R_DATA` |
| `T4` | `ST_R_DATA` | `m_axi_rready = 1`，`m_axi_rvalid = 1`，`m_axi_rlast = 1`，`cmd_op = CMD_BURST_NEXT`，`cmd_data[7:0] = 8'd3` | `r_fire` 与 `cmd_exec_ok` 同时有效，锁存 `next_burst_cmds_q <= 8'd3`；因 `m_axi_rlast = 1` 且未置位等待标志，次拍直接返回 `ST_AR_PREP` |
| `T5` | `ST_AR_PREP` | `eff_burst_cmds = min(3, rem_cap_cmds, max_4kb_cmds, 255)` | 锁存 `burst_cmds_q <= 8'd3`，复位 `next_burst_cmds_q <= 8'd1`，进入 `ST_AR_REQ` |
| `T6` | `ST_AR_REQ` | `m_axi_arvalid = 1`，`m_axi_arlen = 8'd2`（连续 3 拍 64 位命令） | 与 `m_axi_arready` 握手后推进 `addr_q += 24`、`rem_q -= 3`，进入 `ST_R_DATA` |
| `T7` | `ST_R_DATA`（第 1 拍） | `cmd_op = CMD_WRITE_REG`，`cmd_offset = 12'h118`（`o_reg_wr_idx = 7'h46`），`o_reg_wr_valid = 1` | `npu_axil_reg_if` 在 `scratch_allocation_valid` 成立时更新 `cfg_shared_scratch_banks_q <= scratch_banks_next_lo`；若 `ia + scratch + SHARED_MIN_PS_BANKS > SHARED_PHYSICAL_BANKS_REG`，同拍自动将 `cfg_shared_ia_banks_q` 钳位为 `1` |
| `T8` | `ST_R_DATA`（第 2 拍） | `cmd_op = CMD_WRITE_REG`，`cmd_offset = 12'h000`，`cmd_data[0] = 1`（`cmd_is_start = 1`），`o_reg_wr_valid = 1` | 触发新任务启动，同时取指器置位 `wait_npu_after_burst_q <= 1'b1` 与 `check_npu_err_q <= 1'b1`；同拍起本突发内后续拍的 `cmd_exec_ok` 被屏蔽为 `0` |
| `T9` | `ST_R_DATA`（第 3 拍） | `m_axi_rvalid = 1`，`m_axi_rlast = 1`（紧随其后的 `CMD_WAIT_IDLE` 填充拍） | 排空本次突发尾拍，因 `wait_npu_after_burst_q = 1` 且 `m_axi_rlast = 1`，次拍转入 `ST_WAIT_NPU` 并释放 `o_axi_active = 0`，将 AXI 读通道交还计算单元 |
| `T10..Tk` | `ST_WAIT_NPU` | `i_npu_start_pending = 1`（首拍过渡），随后 `i_npu_busy = 1` | 计算单元在新分区下执行任务；取指器停留在 `ST_WAIT_NPU`，不发起任何 AXI 读请求 |
| `Tk+1` | `ST_WAIT_NPU` | `npu_ready_for_fetch = 1`，检查 `check_npu_err_q && (i_npu_last_err != 2'b00)` | 若任务无错误且 `rem_q > 0`，进入 `ST_AR_PREP` 预取下一层命令；若 `rem_q == 0` 或遇到 `CMD_END`，置位 `o_cmd_done_pulse = 1` 并返回 `ST_IDLE` |

### 1.4 握手约束与异常恢复行为

1. **4KB 边界与总线宽度裁切**：在 `ST_AR_PREP` 阶段，`npu_cmd_fetcher` 根据 `addr_q[11:3]` 计算当前地址到下一个 4KB 边界剩余的 64 位命令数 `cmds_to_4kb = 10'd512 - {1'b0, addr_q[11:3]}`，并对 `next_burst_cmds_q`、剩余命令数 `rem_q`、`max_4kb_cmds` 及总线容量上限 `bus_cap_cmds`（64 位总线为 255，32 位总线为 64）取最小值作为 `eff_burst_cmds`，严格满足 AXI4 单次突发不跨越 4KB 边界的协议要求。
2. **启动脉冲一拍过渡保护**：当 `CMD_WRITE_REG` 写入启动寄存器使 `cmd_is_start = 1` 后，`npu_axil_top` 通过 `i_npu_start_pending`（对应顶层 `npu_start_pending_q`）在 `i_npu_busy` 尚未拉高的过渡拍内保持 `npu_ready_for_fetch = 0`，防止取指器在任务真正启动前提前发出下一批 AXI 读请求并抢占总线。
3. **动态重分区合法性与安全切换**：`REG_SHARED_SCRATCH_BANKS`（`0x118`）的写入仅在 NPU 空闲期经由命令流或 CPU 寄存器写端口生效。更新 `cfg_shared_scratch_banks_q` 后，新的 `cfg_shared_scratch_bytes` 立即作用于 `npu_local_sram_router.i_local_sram_bytes`，而 `ia_ps_shared_ram` 的物理存储体分配将在下一条启动任务配置脉冲（`cfg_valid`）时同步生效。
4. **背压与错误恢复**：
   - **总线背压**：在 `ST_AR_REQ` 期间若 `m_axi_arready = 0`，取指器保持 `m_axi_arvalid = 1` 与地址、突发长度不变；在 `ST_R_DATA` 期间 `m_axi_rready` 恒为 `1`，若 `m_axi_rvalid = 0`，`r_fire = 0`，内部计数与状态保持冻结。
   - **配置非法（`ERR_BAD_CFG = 2'b11`）**：在 `ST_IDLE` 接收到 `i_start_pulse = 1` 时，若 `i_cmd_count == 16'd0` 或 `i_base_addr[2:0] != 3'b000`（未按 8 字节对齐），不启动任何 AXI 传输，单拍置位 `o_cmd_err <= ERR_BAD_CFG` 与 `o_cmd_done_pulse <= 1'b1`。
   - **总线读错误（`ERR_AXI_BUS = 2'b10`）**：若突发中任一拍出现 `m_axi_rresp != 2'b00`，立即锁存 `bus_err_q <= 1'b1` 并屏蔽后续拍的 `cmd_exec_ok`，继续消费至 `m_axi_rlast = 1` 以保持 AXI 协议完整，随后以 `ERR_AXI_BUS` 终止并返回 `ST_IDLE`。
   - **子任务失败（`ERR_NPU_TASK = 2'b01`）**：在 `ST_WAIT_NPU` 等待屏障解除后，若 `check_npu_err_q = 1` 且 `i_npu_last_err != 2'b00`，立即终止剩余命令流，置位 `o_cmd_err <= ERR_NPU_TASK` 与 `o_cmd_done_pulse <= 1'b1` 并回到 `ST_IDLE`。

### 1.5 总线归属权移交与全局写反压逐级传播时序

下图给出了 `npu_cmd_fetcher` 状态机、顶层 `o_axi_active` 总线归属切换以及外部 AXI4 写通道停顿触发的端到端反压传播路径。

![命令流提取状态机与全局反压数据流](figures/cmd_fetcher_backpressure_flow.png)

1. **`o_axi_active` 总线归属权移交与无死锁机制**：
   - `npu_cmd_fetcher.o_axi_active` 由组合逻辑 `(state_q == ST_AR_REQ) || (state_q == ST_R_DATA)` 驱动，连接至 `npu_axil_top` 中的读通道复用选择线 `cmd_axi_active`。
   - 当 `cmd_axi_active = 1` 时，`int_m_axi_ar*`/`r*` 仅对取指器开放，计算引擎侧 `core_m_axi_arready` 与 `core_m_axi_rvalid` 恒为 `0`；当 `cmd_axi_active = 0` 时，读通道完全移交给计算引擎 DMA，取指器侧 `cmd_m_axi_arready` 与 `cmd_m_axi_rvalid` 恒为 `0`。顶层同时以 `m_axi_arlock = (npu_busy || cmd_axi_active) ? 2'b01 : 2'b00` 向外部互连标示主端口活跃态。
   - **无争抢与防死锁保证**：取指器只有在 `ST_WAIT_NPU` 采样到 `npu_ready_for_fetch = !i_npu_busy && i_npu_sa_ready && i_core_axi_idle && !i_npu_start_pending` 全部成立时才允许进入 `ST_AR_PREP` 准备夺取读总线，其中 `i_core_axi_idle`（`npu_axi_idle`）验证 `core_m_axi_arvalid`、`m_axi_awvalid`、`m_axi_wvalid`、`core_m_axi_rready`、`m_axi_bready`、`core_m_axi_rvalid` 与 `m_axi_bvalid` 均为 `0`，确保计算引擎无在途 AXI 事务。反之，一旦取指器发出启动命令（`cmd_is_start = 1`）或 `CMD_WAIT_IDLE`，状态机在本突发 `m_axi_rlast` 拍立即退回 `ST_WAIT_NPU` 并拉低 `o_axi_active = 0`，将读通道无条件交还 DMA，从而杜绝取指器与 DMA 争抢读通道或在等待任务完成时占用总线导致死锁。

2. **外部 AXI 写反压沿写回链路至 `WAIT_IDLE` 的逐级传播**：
   当外部 AXI4 互连或片外存储器拉低 `m_ext_axi_awready = 0` 或 `m_ext_axi_wready = 0` 时，反压沿以下 7 级硬件节点逐级传递，在无丢数前提下暂停任务完成并阻塞命令流预取：

| 传播层级 | 模块实例 | 触发输入信号 | 内部缓冲与反压响应 | 向上游输出信号 |
| :--- | :--- | :--- | :--- | :--- |
| 第 1 级 | `npu_local_sram_router` | `m_ext_axi_awready = 0` 或 `m_ext_axi_wready = 0` | 外部写无法握手，8 深度按序写队列逐步填满（`wr_q_full = 1`） | 拉低 `s_axi_awready = 0`、`s_axi_wready = 0`（对应 `int_m_axi_awready/wready = 0`） |
| 第 2 级 | `axi_dual_block_dma` + `axi_block_dma_arbiter` | `int_m_axi_awready = 0` / `int_m_axi_wready = 0` | `u_write_data_buffer` 2 项寄存缓冲满，停止消费源数据，保持 `wr_dma_busy = 1` | 拉低 `wr_src_wready = 0`，仲裁器输出 `oa_src_wready = 0`（或 `dw_src_wready = 0`） |
| 第 3 级 | `oa_writer` | `dma_src_wready = 0`、`dma_busy = 1` | 在 `S_WRITE` 状态暂停输出节拍推进，维持 `oa_calc_over_r = 0` 与 `o_vce_idle = 0` | 拉低 `output_ready = 0`（即 `fuse_out_ready = 0`） |
| 第 4 级 | `npu_fusion_add` | `i_out_ready = 0`（或残差 `dw_rd` 预取未完成） | `ST_OUT` 暂停递增 `out_beat_q` 并保持 `fuse_hold_fetch_q = 1`；旁路模式或 `ST_COLLECT` 满时停止接收打包数据 | 拉低 `o_in_ready = 0`（即 `pk_out_ready = 0`），并维持 `o_fuse_hold_fetch = 1` |
| 第 5 级 | `requant_to_oa_packer` + `vec_requant` | `pk_out_ready = 0` 或 `fuse_hold_fetch = 1` | 打包器用 1 项 `skid_valid_q` 吸收当拍在途数据后拉低 `rq_out_ready = 0`；`vec_requant` 通过 `pipe_advance = !o_out_valid || i_out_ready` 冻结 7 级流水，输入侧 `skid_valid_q` 吸收已发出的 1 周期同步 SRAM 读响应 | 停止发出 `o_fetch_req = 0`，并同步拉低 `o_s16_quant_ready = 0` |
| 第 6 级 | `ps_result_ring_bridge` + `npu_matrix_engine` | `i_fetch_req = 0`（或 `i_ps_ram_*_busy = 1`） | 共享 PS SRAM 环形结果池水位触顶，拉低 `o_group_ready = 0` / `o_dw_ready = 0` 并维持 `o_inplace_busy = 1`；矩阵调度器暂停派发新分块 | `npu_matrix_engine` 维持 `o_ctrl_sa_ready = 0`、`o_controller_done_valid = 0`，`npu_top` 保持 `done_valid = 0` |
| 第 7 级 | `npu_axil_reg_if` + `npu_cmd_fetcher` | `npu_done_valid = 0`、`npu_sa_ready = 0` | `npu_axil_reg_if` 保持 `npu_busy_q = 1`；取指器在 `ST_WAIT_NPU`（启动隐式屏障或 `CMD_WAIT_IDLE` 显式屏障）持续判定 `npu_ready_for_fetch = 0` | 维持 `o_axi_active = 0`，不发起下一层取指，直至外部写通并排空全部在途事务 |

---

## 二、写回残差融合（F1-A）流水线与背压时序

### 2.1 涉及模块与流水级划分

F1-A 写回流式残差融合链路集成在 `rtl/npu/top/npu_output_pipeline.sv` 中，串联五个子模块，将卷积输出重量化与定点残差加法（`ADD_S8`）合并在单次写回流程内完成：

1. `rtl/npu/writeback/bridge/ps_result_ring_bridge.sv`：统一结果池桥接器，向 `vec_requant` 提供主动窄 Fetch 握手接口（`o_fetch_avail`、`i_fetch_req`、`o_fetch_grant`、`o_fetch_rsp_valid`、`o_fetch_rsp_data`），在 `o_fetch_grant` 后经 1 周期同步 SRAM 读取输出 `o_fetch_rsp_valid`（由寄存器 `rsp_valid_q` 驱动）。
2. `rtl/npu/writeback/requant/vec_requant.sv`：主动窄 Fetch 重量化引擎，内部包含 2 项全寄存输入缓冲（`in_buf_valid_q` 与 `skid_valid_q`）以及固定 7 级计算流水线（`p_stages = requant_pkg::REQUANT_LATENCY = 7`，由 `pipe_valid_q[6:0]` 追踪）。在融合计算阶段，其 `i_vec_add_en` 与 `i_vec_add_valid` 接口被 `npu_fusion_add` 分时复用。
3. `rtl/npu/writeback/packer/requant_to_oa_packer.sv`：零 BRAM 单拍打包模块，内置主输出寄存器（`out_valid_q`）与 1 项输出 Skid Buffer（`skid_valid_q`），其上游反压信号 `o_in_ready` 仅由本地寄存器状态（`out_can_load = !skid_valid_q`）决定，切断组合反压环路。
4. `rtl/npu/writeback/fusion/npu_fusion_add.sv`：残差融合控制器，位于 `requant_to_oa_packer` 与 `oa_writer` 之间。内部包含主状态机（`ST_WAIT_TILE`、`ST_COLLECT`、`ST_COMPUTE`、`ST_DRAIN`、`ST_OUT`）与并行残差预取状态机（`RD_IDLE`、`RD_REQ`、`RD_WAIT`、`RD_DONE`），配有 32 项 64 位分块缓冲 `buf_a_lo/buf_a_hi`、`buf_b_lo/buf_b_hi`、`buf_mask` 以及 8 项 32 位中间累加器 `buf_acc[p_compute_lanes][0:7]`。
5. `rtl/npu/writeback/writer/oa_writer.sv`：输出激活写回控制器，包含五态状态机（`S_IDLE`、`S_REQ`、`S_START`、`S_WRITE`、`S_DONE`），向 `npu_fusion_add` 提供当前分块几何信息（`o_fuse_tile_ready`、`o_fuse_tile_offset`、`o_fuse_row_stride`、`o_fuse_tile_rows`、`o_fuse_beats_per_row`）。

当 `i_fuse_add_en = 0`（或向量模式 `i_run_vector = 1`）时，`fuse_active = 0`，`npu_fusion_add` 进入 0 周期组合旁路模式（`o_out_valid = i_in_valid`、`o_in_ready = i_out_ready`、`o_out_data = i_in_data`）。

![F1-A 写回融合流水线与残差读取对齐时序](figures/timing_f1a_fusion_pipeline.png)

### 2.2 逐拍时序阶段表

以 `fuse_active = 1`、64 位总线、4 通道量化（`p_compute_lanes = 4`）执行一个卷积输出分块（Tile T）为例，逐拍时序如下：

| 周期阶段 | 主模块状态 | 关键信号与握手事件 | 数据通路与对齐动作 |
| :--- | :--- | :--- | :--- |
| `T0` | `oa_writer: S_IDLE`；`npu_fusion_add: ST_WAIT_TILE / RD_IDLE` | `o_fuse_tile_ready = 1`（`!i_vce_mode && cfg_has_tiles && !cfg_lat_tick`） | `npu_fusion_add` 锁存分块几何信息 `total_beats_q`、`n_groups_q = {total_beats_c, 1'b0}`、`last_sb_q`，计算残差首址 `rd_base_addr_q <= i_fuse_rhs_base + i_tile_offset` 及合并标志 `rd_coalesce_q`；主状态进入 `ST_COLLECT`，残差预取状态进入 `RD_REQ` |
| `T1` | `npu_fusion_add: RD_REQ`；`ps_result_ring_bridge` | `o_dw_rd_req = 1`、`i_dw_rd_granted = 1` 触发 `o_dw_rd_start = 1`；同时 `vec_requant` 发出 `o_fetch_req = 1` | 残差 B 分块通过空闲的 `dw_rd` DMA 通道发起读取并进入 `RD_WAIT`；`ps_result_ring_bridge` 在 `!i_ram_rd_busy` 时返回 `o_fetch_grant = 1`，驱动 `o_ram_rd_en` 与 `o_ram_rd_addr` |
| `T2` | `ps_result_ring_bridge` -> `vec_requant` | `o_fetch_rsp_valid = 1`（`rsp_valid_q = 1`） | 共享 PS SRAM 1 周期同步读返回数据进入 `vec_requant` 的输入头槽 `in_buf_data_q`，`in_buf_valid_q <= 1'b1` |
| `T3..T9` | `vec_requant` 7 级流水 | `pipe_valid_q[0]` 逐拍移位至 `pipe_valid_q[6]`（`REQUANT_LATENCY = 7`） | `requant_compute_lane` 完成乘法、移位舍入、零点偏移与激活钳位；与此同时，残差 B 的 64 位数据拍经 `i_dw_rd_raw_valid` 写入 `buf_b_lo/buf_b_hi[rd_beat_q]`，完成后 `i_dw_rd_done = 1` 使 `st_rd_q <= RD_DONE` |
| `T10` | `vec_requant` -> `requant_to_oa_packer` | `o_out_valid = 1`、`i_out_ready = 1` | 打包器将 4 路 S8 输出两拍拼装为 1 拍 64 位数据，锁存至 `out_valid_q/out_data_q/out_mask_q` |
| `T11..Tc` | `npu_fusion_add: ST_COLLECT` | `i_in_valid = 1`、`o_in_ready = 1`（`collect_fire = 1`）；在 Tile T 末拍 Fetch 处 `i_tile_fetch_last = 1` | 收集卷积结果 A 至 `buf_a_lo/buf_a_hi[wr_beat_q]` 与 `buf_mask`；当 `i_tile_fetch_last` 拉高时，置位 `fuse_hold_fetch_q <= 1'b1`，通过 `o_fuse_hold_fetch` 屏蔽 `vec_requant.i_fetch_avail`，暂停预取 Tile T+1 |
| `Tc+1` | `npu_fusion_add: ST_COLLECT` -> `ST_COMPUTE` | `collect_full && (st_rd_q == RD_DONE) && !i_rq_pipe_busy` | 确认 A 分块收齐、残差 B 预取完成且 `vec_requant` 7 级流水完全排空，主状态进入 `ST_COMPUTE`，残差状态复位至 `RD_IDLE` |
| `Tc+2..Td` | `npu_fusion_add: ST_COMPUTE` | 按子批 `sb_q`、三阶段 `phase_q = 0, 1, 2` 与 8 槽位 `slot_q = 0..7` 驱动 `o_vec_add_en = 1`、`o_vec_add_valid = 1` | 每 8 组（32 字节）执行三轮分时复用：`phase 0` 缩放 `a + in1_zp`，`phase 1` 缩放 `b + in2_zp`，`phase 2` 缩放累加和并加 `out_zp` 钳位。输入经 `vec_add_value_q` 寄存 1 拍后进入 `vec_requant` 7 级通道，因此 `wb_s0`（写 `buf_acc`）与 `wb_s1`（读取 `pipe_slot_q[5]` 预读的 `acc_wb_rd_q` 并相加回写 `buf_acc`）在 `pipe_vld_q[6]` 对齐，`wb_s2`（写回融合 S8 至 `buf_a_lo/buf_a_hi`）在 `pipe_vld_q[7]` 对齐 |
| `Td+1..Td+8` | `npu_fusion_add: ST_DRAIN` | `launch_any = 0`，`pipe_vld_q` 逐拍右移清零 | 排空最后 8 拍在途融合流水，待 `pipe_vld_q == 8'd0` 时切换至 `ST_OUT` 并清零 `out_beat_q` |
| `Td+9` | `npu_fusion_add: ST_OUT`；`oa_writer: S_IDLE -> S_REQ` | `o_out_valid = 1`（`output_valid = 1`） | `oa_writer` 检测到 `output_valid = 1` 后进入 `S_REQ`，拉高 `write_oa_req = 1` 向共享写 DMA 申请通路 |
| `Td+10` | `oa_writer: S_REQ -> S_START` | `write_oa_granted = 1` | `oa_writer` 计算连续行合并条件 `coalesce_tile_calc`，次拍进入 `S_START` 并拉高 `dma_start = 1` |
| `Td+11..Te` | `oa_writer: S_WRITE` | `dma_src_wvalid = 1`、`dma_src_wready = 1`、`output_ready = 1`（`out_fire = 1`） | 逐拍将融合后的 64 位数据发送至写 DMA；发送完最后一拍（`out_beat_q + 1 >= total_beats_q`）时，清零 `fuse_hold_fetch_q <= 1'b0` 解除对 `vec_requant` 的 Fetch 冻结，回到 `ST_WAIT_TILE`；`oa_writer` 在 `dma_done` 上升沿更新下一分块坐标与基址并返回 `S_IDLE` |

### 2.3 握手约束与背压传递机制

1. **残差读取地址与合并对齐**：`npu_fusion_add` 利用 `oa_writer` 在 `S_IDLE` 阶段输出的 `o_fuse_tile_offset = tile_base_addr_cur - cfg_dst_base`，将残差源基址 `i_fuse_rhs_base` 精确对齐至当前输出分块的内存偏移 `rd_base_addr_q = i_fuse_rhs_base + i_tile_offset`。当行步长等于有效行字节数且分块行数大于 1 时，置位 `rd_coalesce_q = 1`，将整块残差合并为单次连续突发读取（`o_dw_rd_rows_to_read = 1`、`o_dw_rd_burst_len_m1 = total_beats_q - 1`）。
2. **共享运算通道互斥约束**：`vec_requant` 的 7 级流水线由卷积重量化与融合加法分时共享。`npu_fusion_add` 通过两级屏障保证零数据竞争：一是利用 `i_tile_fetch_last` 触发 `o_fuse_hold_fetch`，阻断 Tile T+1 进入 `vec_requant`；二是等待 `i_rq_pipe_busy = 0`（确认 `pipe_valid_q`、`in_buf_valid_q`、`skid_valid_q` 及 `i_fetch_rsp_valid` 全为空）后才允许拉高 `o_vec_add_en`。
3. **三级解耦背压传递**：
   - 当下游写 DMA 写数据通道忙（`dma_src_wready = 0`）时，`oa_writer` 拉低 `output_ready`，使 `npu_fusion_add` 在 `ST_OUT` 状态暂停递增 `out_beat_q` 并维持 `fuse_hold_fetch_q = 1`。
   - 在非融合旁路模式或 `ST_COLLECT` 缓冲满（`collect_full = 1`）时，`npu_fusion_add.o_in_ready = 0` 反压 `requant_to_oa_packer`；打包器利用 1 项 `skid_valid_q` 吸收当拍在途数据，次拍将 `o_in_ready` 置 `0` 反压 `vec_requant`。
   - `vec_requant` 通过 `pipe_advance = !o_out_valid || i_out_ready` 同步冻结全部 7 级计算流水线，并利用输入侧 `skid_valid_q` 吸收来自 `ps_result_ring_bridge` 的已发出 1 周期同步 SRAM 读响应，同时拉低 `o_fetch_req`，保证全链路零数据丢失且无组合反压长链。

---

## 三、片上存储路由、三路并发与反向重叠校验时序

### 3.1 涉及模块与地址空间约定

本场景涉及三个片上存储与向量控制模块：

- `rtl/axi_top/npu_local_sram_router.sv`：片上统一 Scratchpad AXI4 拦截与 64 位/128 位桥接器，基址固定为 `LOCAL_BASE_ADDR = 32'hF000_0000`，动态有效区间为 `[32'hF000_0000, 32'hF000_0000 + eff_sram_bytes)`。模块不含独立物理 SRAM，读写端口 `o_sp_rd_*` / `o_sp_wr_*` 直连 `npu_top` 内部 64 KiB 统一存储池，读写各配备 8 项按序跟踪队列（`WR_Q_DEPTH = 8`、`RD_Q_DEPTH = 8`）。
- `rtl/npu/buffers/ia_ps_shared_ram.sv`：1R1W 128 位宽共享物理存储体阵列，按 `cfg_ia_banks`（合法值 1/2/4，独热寄存于 `ia_banks_q`）与 `cfg_scratch_banks` 动态划分为低位交织 IA 区（存储体 `0` 恒属 IA，存储体 `1..3` 按配置在 IA/PS 间切换）、高位寻址 PS 区（存储体 `4` 及以上恒属 PS）以及顶部 Scratchpad 区（满足 `p_banks - 1 - sb < cfg_scratch_banks` 的物理存储体 `bank_is_scratch[sb] = 1`）。
- `rtl/npu/conv/vector/vector_control.sv`：包含配置与重叠校验器 `vector_config_check`（状态机 `IDLE`、`CALCULATE`、`CAPTURE`、`FIELDS`、`RANGE_SELECT`、`RANGE_ADD`、`RANGE_COMPARE`、`COMPLETE`）以及向量执行主控 `vector_engine_control`。

![片上存储路由三路并发与反向重叠校验时序](figures/timing_sram_router_overlap.png)

### 3.2 逐拍时序阶段表

下表分为两部分：前段（`T0..T4`）展示 `npu_local_sram_router` 命中 `0xF000_0000` 区间时的 1 周期同步读与 0 等待写，以及与 `ia_ps_shared_ram` 中 IA、PS 端口的三路并发访问；后段（`V0..V6`）展示 `vector_control` 在空间算子启动前对反向重叠与非法越界的逐拍检查及 `o_error = 2'b01` 拒绝时序。

| 周期阶段 | 涉及模块与状态 | 关键信号与端口行为 | 硬件动作与时序结果 |
| :--- | :--- | :--- | :--- |
| `T0` | `npu_local_sram_router`（读通道）；`ia_ps_shared_ram` | `s_axi_arvalid = 1`、`s_axi_araddr = 32'hF000_0000`（`ar_is_local = 1`）、`s_axi_arlen = 8'd1`；同拍 `ia_read_en = 2'b01`、`ps_write_en = 4'b0001` | 路由器判定 `ar_is_local = 1` 且 `!rd_q_full`，当拍拉高 `s_axi_arready = 1`（`ar_fire = 1`）并驱动 `o_sp_rd_en = 1`、`o_sp_rd_addr = 0`；锁存 `loc_r_lane_q <= 1'b0`、`loc_r_data_vld_q <= 1'b1`。在 `ia_ps_shared_ram` 内，IA 读访问低位物理块、PS 写访问中间物理块、Scratchpad 读访问顶部物理块 `p_banks - 1`，三路物理存储体完全独立，同拍零冲突并行执行 |
| `T1` | `npu_local_sram_router`（读返回 + 写并发） | `s_axi_rvalid = 1`、`s_axi_rdata = i_sp_rd_data[63:0]`、`s_axi_rresp = 2'b00`、`s_axi_rlast = 0`；同拍发起本地写 `s_axi_awvalid = 1`、`s_axi_awaddr = 32'hF000_0020`、`s_axi_wvalid = 1`、`s_axi_wlast = 1` | 1 周期后 `ia_ps_shared_ram` 经 `sp_rd_phys_bank_q` 返回 128 位读数据，路由器按 `loc_r_lane_q = 0` 输出低 64 位；若 `s_axi_rready = 1`，同拍驱动第 2 拍读地址 `sram_raddr = 1`（高 64 位）并置 `loc_r_data_last_q <= 1'b1`。同时写通道 `aw_is_local = 1` 当拍完成 AW 与 W 握手（`w_local_fire = 1`），`o_sp_wr_en = 1`、`o_sp_wr_data = {s_axi_wdata, s_axi_wdata}`、`o_sp_wr_mask = {8'h00, s_axi_wstrb}`，0 等待写入物理存储体，并递增 `wr_local_b_cnt_q` |
| `T2` | `npu_local_sram_router`（读末拍 + 写响应） | `s_axi_rvalid = 1`、`s_axi_rdata = i_sp_rd_data[127:64]`、`s_axi_rlast = 1`；`s_axi_bvalid = 1`、`s_axi_bresp = 2'b00` | 返回突发读第 2 拍并完成读队列出队（`rd_r_ptr_q` 递增）；同拍写响应通道检测到 `wr_local_b_rdy = 1`，直接返回 `s_axi_bvalid = 1`、`s_axi_bresp = 2'b00`，完成本地写事务 |
| `V0` | `vector_config_check: IDLE -> CALCULATE` | `start = 1`，空间算子配置有效（`spatial = 1`） | 依次在 `CALCULATE` / `CAPTURE`（`phase = 0..9`）分时复用单个 16x16 乘法器，计算 `kernel_count_int`、`position_count_int`、`input_bytes_val`、`output_bytes_val`，并在 `phase = 8, 9` 计算安全重叠余量 `safe_margin_pixels = pad_top * input_w + pad_left` 与 `safe_margin_bytes_q`（满足 `spatial_stride_zero_margin` 时清零为 `0`） |
| `V1` | `vector_config_check: FIELDS` | 检视 `fields_ok`（含静态字段 `static_fields_ok_q`、核尺寸上限 `kernel_limit_ok_q` 与末坐标合法性） | 若字段合法，清零 `range_index <= 0` 并进入 `RANGE_SELECT`；若非法则置位 `error_int <= 1` 并直接跳至 `COMPLETE` |
| `V2` | `vector_config_check: RANGE_SELECT` | 按 `range_index`（`0` 为输出区间，`1` 为输入区间，`2..5` 为右侧操作数/偏置/量化参数）选择 `selected_base` 与 `selected_bytes` | 寄存 `range_base_q`、`range_bytes_q`，同时提前完成低 8 位求和 `{range_end_carry, range_end_low}`，进入 `RANGE_ADD` |
| `V3` | `vector_config_check: RANGE_ADD` | 高 25 位带进位求和生成 33 位 `range_end_q`；计算 33 位差值 `range_delta_q <= {1'b0, range_base_q} - {1'b0, cfg.output_base}` | `range_delta_q[32] == 0` 表示 `input_base >= output_base`（`output_le_range = 1`，即 Zero-WAR 反向重叠方向）；检查 `range_size_ok`，进入 `RANGE_COMPARE` |
| `V4` | `vector_config_check: RANGE_COMPARE` | 比较 `range_before_output`、`output_before_range` 与 `safe_overlap_ok` | 当 `range_index == 1` 且输入输出存在区间重叠时：若满足 `spatial_overlap_ok`（`output_le_range`、`output_w <= input_w`、`range_delta_val >= safe_margin_bytes_q` 且通道对齐）或 `add_overlap_ok` / `softmax_overlap_ok` / `zo_overlap_ok`，放行并推进下一 `range_index`；若任一区间发生 32 位地址溢出（`range_end_q[32] = 1`）或违反安全重叠条件，立即置位 `error_int <= 1` 并进入 `COMPLETE` |
| `V5` | `vector_config_check: COMPLETE`；`vector_engine_control: CHECK_WAIT` | `done = 1`、`error = 1`（即 `config_check_done = 1`、`config_check_error = 1`） | `vector_engine_control` 在 `CHECK_WAIT` 采样到错误，组合逻辑赋 `error_local = 2'b01`，锁存 `o_error <= 2'b01`，状态机转入 `FAILED` 且不触发 `o_dma_cfg_valid`；同时 `vector_config_check` 清零 `o_read_end_int[0..3]` |
| `V6` | `vector_engine_control: FAILED` | `o_done_valid = 1`、`o_error = 2'b01` | 向上层寄存器接口上报配置/越界错误，待 `i_done_ready = 1` 握手后返回 `IDLE`，全程未发起任何片外或片上内存写入 |

### 3.3 握手约束与冲突保护机制

1. **片上与片外混合事务保序**：`npu_local_sram_router` 使用独立的 8 项环形队列 `wr_q_local` 与 `rd_q_local` 记录每一笔在途 AXI 事务归属（本地 Scratchpad 或外部 AXI 总线）。当队头为外部事务时，本地读状态机保持等待直至外部 `m_ext_axi_rlast` 握手完成；同理，本地写响应 `s_axi_bvalid` 仅在队头为本地写且 `wr_local_b_cnt_q != 0` 时返回，严格维持单 ID AXI4 的按序响应语义。对于未命中 `[32'hF000_0000, local_end_addr)` 的外部地址，AR/R/AW/W/B 通道均以 0 气泡组合直通。
2. **三路物理隔离与同址读写抑制**：在 `ia_ps_shared_ram` 中，Scratchpad 占用的物理块完全由 `bank_is_scratch[bank]` 切换至 `sp_rd_*`/`sp_wr_*` 端口，而 IA 与 PS 区域的越界检测 `ps_read_range` / `ps_write_range` 自动将上限约束在 `avail_banks = p_banks - cfg_scratch_banks` 之内。若任意 IA 或 PS 端口发生同块冲突（`ia_rd_conf_global`、`ps_rd_conf_terms` 等）、同址读写冲突（`collision_raw`）或越界访问，模块立即在末端抑制写使能（`write_en[bank] = access_enabled && wr_any_raw && !collision_raw`）并锁存 `capacity_fault = 1` 直至下一次合法 `cfg_valid` 复位。
3. **Zero-WAR 反向重叠的硬件安全边界**：对于池化与深度卷积等空间算子，允许输出基址位于输入基址之前或重合（`output_base <= input_base`），但要求两者偏移差 `range_delta_val = input_base - output_base` 不小于 `safe_margin_bytes_q`（当步长 `stride_h >= 2`、`stride_w >= 2` 且填充小于步长时余量为 `0`），从而保证逐像素写回永远不会覆盖尚未读取的感受野输入像素；对于 `ADD_S8` 与 `SOFTMAX_S8`，只要 `output_base <= input_base` 即允许就地覆写。任何不满足上述条件的重叠、尺寸溢出或字段越界均在启动前被 `vector_config_check` 拦截并以 `err = 2'b01` 拒绝。

---

## 四、DMA 仲裁与多在途突发掩盖外部读取延迟的时序分析

### 4.1 涉及模块与多在途队列结构

外部存储访问与多客户端复用由以下两个模块协同完成：

- `rtl/npu/dma/block/axi_block_dma_arbiter.sv`：共享 DMA 仲裁前端，统一调度五类块读客户端（`C_DW`、`C_KERNEL`、`C_QUANT`、`C_BIAS`、`C_IA`）、一类卷积窗口客户端（`C_WINDOW`）以及两类独立写客户端（`dw_wr_req` 与 `oa_req`）。
- `rtl/npu/dma/block/axi_dual_block_dma.sv`：双路块 DMA 引擎，内部整合线性块引擎 `u_linear`（`axi_linear_block_dma`）、两项地址/写数据寄存缓冲 `u_read_address_buffer` / `u_write_data_buffer`（`dma_register_buffer`）、4KB 边界拆分与范围保护器 `u_read_guard`（`conv_axi_read_guard`，`SPLIT_GEMM_4K = 1`、`READ_OUTSTANDING = 4`）与 `u_write_guard`（`axi_write_page_guard`，`WRITE_OUTSTANDING = 4`）、读通道复用器 `u_read_mux`（`conv_axi_read_mux`）、卷积窗口请求队列 `u_window_queue`（`conv_window_queue`，`DEPTH = WINDOW_OUTSTANDING = 4`，`p_frontend_outstanding = 3`）以及图像展开与窗口缓存前端 `u_frontend`（`conv_im2col_frontend`，默认 `CONV_CACHE_SETS = 128`、`CONV_CACHE_WAYS = 2`、`CONV_LINE_BYTES = 16`、`CACHE_RESPONSE_DEPTH = 2`）。

### 4.2 优先级仲裁、读写全双工与 8 周期延迟掩盖时序

在典型 64 位 AXI4 外部存储系统（每拍 8 字节，首拍读延迟为 8 个时钟周期）下，若采用单笔阻塞式读取，每次 16 字节突发（2 拍数据）的有效总线利用率仅为 `2 / (8 + 2) = 20%`。本架构通过“仲裁器多在途描述符队列 + 读地址寄存缓冲 + 4 笔在途 AXI AR 流水 + 窗口缓存供数重叠”将外部 8 周期首拍延迟完全隐藏在连续突发与计算供数过程之中。

| 周期阶段 | 模块与通道 | 关键信号与队列状态 | 延迟掩盖与重叠行为 |
| :--- | :--- | :--- | :--- |
| `T0` | `axi_block_dma_arbiter` | `kernel_req = 1`、`ia_req = 1`、`rd_pending_count_q = 0` | 固定优先级译码遵循 `C_DW > C_KERNEL > C_QUANT > C_BIAS > C_IA > C_WINDOW`，在 `rd_pending_count < 4`（卷积模式 `< 2`）且 `rd_client_inflight[C_KERNEL] < 2` 时，锁存 `rd_grant_client <= C_KERNEL` |
| `T1` | `axi_block_dma_arbiter` | `kernel_granted = 1`、`kernel_start = 1`（`rd_client_accept[C_KERNEL] = 1`） | 锁存第一条描述符至寄存命令级 `rd_dma_start_q <= 1'b1`、`rd_dma_tag_q <= C_KERNEL`，`rd_pending_count_q` 增至 `1`，`rd_client_inflight[C_KERNEL]` 增至 `1`，同时清零 `rd_grant_client <= C_NONE` |
| `T2` | `axi_dual_block_dma`（`u_linear` + `u_read_address_buffer`）；`axi_block_dma_arbiter` | `rd_dma_start_ready = 1` 接收命令 0；同拍仲裁器向下一请求方（`C_KERNEL` 第二槽或 `C_IA`）授予 `rd_grant_client` | 命令 0 进入 `u_linear` 生成首笔读突发 `linear_arvalid = 1`，经 `u_read_address_buffer` 与 `u_read_guard` 输出 `m_axi_arvalid = 1`（Burst 0）；同时 `rd_dma_start_q` 释放，仲裁器启动下一条命令握手（连续命令仅保留 2 周期接收间隔） |
| `T3..T9` | `u_linear` / `u_read_guard` -> `m_axi_ar*`；`u_write_guard` -> `m_axi_aw*/w*` | Burst 0 处于 8 周期外部存储读等待窗口；期间连续发出 Burst 1、Burst 2、Burst 3（`READ_OUTSTANDING = 4`）；同时写通道独立发出 `oa_req` / `oa_start` -> `m_axi_awvalid`、`m_axi_wvalid` | 在 Burst 0 的首拍读数据尚未返回的 8 个周期内，读引擎持续压满 4 笔在途 AR 突发，且 `oa_writer` 通过独立写通道（`wr_active`、`u_write_data_buffer`、`u_write_guard`）并行执行前序分块写回，读写全双工无相互阻塞 |
| `T10..T11` | `m_axi_r*` -> `u_linear` -> `axi_block_dma_arbiter` | `m_axi_rvalid = 1`、`m_axi_rready = 1`，Burst 0 数据拍返回并解包输出 `kernel_wr_valid`、`kernel_wr_data` | 经过 8 周期首拍延迟后，Burst 0 数据到达并按 `rd_response_tag` 路由至目标客户端；尾拍 `m_axi_rlast = 1` 触发 `linear_done` / `kernel_done`，释放 1 个在途名额（`rd_pending_count_q` 减 1），仲裁器立刻补充下一笔读命令 |
| `T12..Tn` | `m_axi_r*` 连续满吞吐返回 | Burst 1、Burst 2、Burst 3 紧随 Burst 0 背靠背返回 `m_axi_rvalid = 1` | 后续突发的 8 周期外部首拍延迟已被前序突发的数据传输与 AR 预发完全覆盖，数据通道维持每拍 64 位连续供数 |
| 卷积并行阶段 | `u_window_queue` + `u_frontend` + `u_read_mux` | `win_req_valid`/`win_req_ready` 逐周期接收最多 4 笔窗口请求（`p_frontend_outstanding = 3`）；`coord_hint_*`/`coord_final_*` 提前解析坐标；`fe_output_valid`/`fe_skid_valid` 双槽缓冲供数 | 命中 2 路组相联 128 组窗口缓存（`CONV_CACHE_SETS = 128`、`CONV_CACHE_WAYS = 2`、`CONV_LINE_BYTES = 16`）的像素直接经 `fe_wr_valid` 与两槽输出寄存缓冲（`fe_input_ready = !fe_skid_valid`）向计算阵列或向量单元供数，与缓存缺失行的后台 `fe_arvalid`/`fe_rvalid` AXI 填充及下一块 `conv_pending` 描述符准备完全重叠 |

### 4.3 握手约束与异常中止恢复

1. **客户端并发配额与配置排空约束**：`axi_block_dma_arbiter` 对各读客户端设置独立的 2 位在途计数器 `rd_client_inflight[0..4]`，其中仅 `C_KERNEL` 允许同时存在 2 笔在途描述符以支撑双缓冲权重预取，其余客户端（`C_DW`、`C_QUANT`、`C_BIAS`、`C_IA`）单次至多 1 笔在途。在切换新任务配置（`conv_cfg_valid = 1`）时，必须等待 `!rd_active && !rd_dma_start_q && rd_grant_client == C_NONE` 且 `axi_dual_block_dma` 内 `configuration_available_q = 1`（即 `!rd_busy && !rd_done && fe_cfg_ready`），确保所有旧在途读事务与后台预取完全排空后才锁存新的 `job_conv` 与 `job_read_guard`。
2. **输出反压隔离与 16 位窗口合并**：`axi_dual_block_dma` 在图像展开前端输出处设置主输出槽（`fe_output_valid`）与第二级 Skid 槽（`fe_skid_valid`），使送往 `u_frontend` 的 `wr_ready`（`fe_input_ready = !fe_skid_valid`）成为纯寄存器输出，切断 `u_window_merge`（`s16_window_coalesce`）到 `conv_im2col_frontend` 的组合反压路径。同样，写数据通路经两项寄存缓冲 `u_write_data_buffer` 隔离 `axi_write_page_guard` 的 4KB 拆包停顿。
3. **总线错误与中止排空语义**：当读响应 `m_axi_rresp[1] = 1` 或写响应 `m_axi_bresp[1] = 1` 出现时，`response_error_pending` 在同拍拉高 `local_abort`，立即封锁所有客户端新的 `*_granted` 授予并取消尚未交付 `u_dma` 的暂存命令（`rd_dma_cancel = local_abort && rd_dma_start_q`，同拍扣减 `rd_pending_count_q` 与对应客户端 `rd_client_inflight`）。已交付至 AXI 总线的在途事务继续按标准协议排空直至完成，同时 `bus_error_event` 在真实响应握手拍锁存 `bus_error` 上报顶层状态寄存器；在卷积模式下（`conv_job_q = 1`），出错读事务不会向加载器拉高 `ia_done` 或 `kernel_done`，避免残缺分块触发错误的计算提交。
