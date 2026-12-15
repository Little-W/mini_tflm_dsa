# 硬件命令流提取器与 NPUC v2 离线编译优化

在面向嵌入式场景的异构计算片上系统（SoC）中，神经网络推理的端到端延迟不仅取决于脉动阵列与向量计算引擎（VCE）的计算吞吐，还受制于主控处理器在推理初始化与逐层调度阶段的软件开销。本文阐述面向 RV32IM 处理器与神经网络处理器（NPU）异构系统的两项协同优化：在硬件层面引入带分布式 RAM 命令预取 FIFO 的 AXI4 命令流提取器（Plan C，对应 `rtl/axi_top/npu_cmd_fetcher.sv`），在软件工具链层面构建 NPUC v2 离线编译器与紧凑重定位快速执行运行时（对应 `scripts/models/npuc_compiler.py`、`drivers/dsa_cmd_stream.h` 与 `drivers/tflm/npu_cmd_stream_op.cc`）。软件侧离线编译器的中间表示、代价模型数值推导与二进制封装细节参见 [sw_compiler_design.md](sw_compiler_design.md)。

## 逐层内存映射寄存器配置瓶颈与硬件命令流提取机制

在传统的逐层驱动模式下，RV32IM 主控处理器须在每一层网络算子启动之前，通过 AXI-Lite 总线依次写入数十个配置寄存器，随后轮询状态寄存器或等待中断响应，再继续配置下一层。对于包含 7 至 30 个算子层的典型卷积神经网络，逐层内存映射（MMIO）寄存器写入会产生数百至上千次跨总线非缓存单拍访问；在 TensorFlow Lite for Microcontrollers（TFLM）运行期，每层算子还需经历图解析、缓冲区查询与参数组装过程，使轻量级处理器在推理初始化和层间切换上消耗大量时钟周期。

为消除主控处理器在层间调度中的逐条寄存器写入开销，系统在 `rtl/axi_top/npu_axil_top.sv` 中集成了独立硬件命令流提取模块 `npu_cmd_fetcher`。主控处理器仅需通过 AXI-Lite 接口访问 3 个控制寄存器即可提交整张计算图的硬件配置序列：向 `NPU_REG_CMD_BASE_ADDR`（偏移 `0x150`）写入 8 字节对齐的命令流首地址，向 `NPU_REG_CMD_STATUS`（偏移 `0x158`）写入 `NPU_CMD_STATUS_DONE` 清除历史完成标志，再向 `NPU_REG_CMD_CTRL`（偏移 `0x154`）写入高 16 位命令总数与最低位启动标志 `NPU_CMD_CTRL_START`。此后，主控处理器只需等待 `NPU_REG_CMD_STATUS` 置起完成位或响应中断，整张网络的多层寄存器配置、层间同步与异常检测均由硬件自主完成。

### 64 位命令字编码与操作码定义

硬件命令流由连续排列的 64 位定长指令字组成，每条指令占用 8 字节内存空间，其位域划分如下表所示。

| 位域范围 | 位宽 | 字段名称 | 功能说明 |
| :--- | :--- | :--- | :--- |
| `[63:62]` | 2 位 | `cmd_op` | 操作码，定义 4 种基础控制与写入动作 |
| `[61:44]` | 18 位 | 保留位 | 预留扩展空间，当前硬件置零不解析 |
| `[43:32]` | 12 位 | `cmd_offset` | 寄存器字节偏移地址，仅 `cmd_offset[11:9] == 3'b000` 为合法区间，索引取 `[40:34]`（即 `cmd_offset[8:2]`） |
| `[31:0]` | 32 位 | `cmd_data` | 32 位寄存器写入数据，或在 `BURST_NEXT` 指令中以低 8 位携带突发条数 |

指令集共定义 4 种操作码，在 `rtl/axi_top/npu_cmd_fetcher.sv` 与 `drivers/dsa_cmd_stream.h` 中保持一致：

1. `WRITE_REG`（编码 `2'b00`）：将 `cmd_data` 写入由 `cmd_offset[8:2]` 索引的内部 32 位配置寄存器。当写入目标指向控制寄存器 `NPU_REG_CTRL`（偏移 `0x000`，即 `cmd_offset[8:2] == 7'h00`）且 `cmd_data[0]`（启动位 `START`）为 1 时，提取器启动当前算子层并置位 `wait_npu_after_burst_q`，将同突发内后续命令字转存至预取 FIFO，待本突发结束后进入等待状态，直至该层计算完成并完成错误校验。
2. `WAIT_IDLE`（编码 `2'b01`）：显式要求提取器等待加速器主体与内部 AXI4 接口空闲，供手动或运行期构建命令流（如 `dsa_cmd_builder_emit_sram_scratch_banks()`）在非启动边界调整统一片上 SRAM 分区寄存器 `NPU_REG_SHARED_SCRATCH_BANKS` 之前建立执行栅栏。
3. `END`（编码 `2'b10`）：标记命令流正常结束，提取器在执行到该指令（或当前读突发最后一拍到达）后拉高完成脉冲 `o_cmd_done_pulse` 并返回空闲状态。
4. `BURST_NEXT`（编码 `2'b11`）：在无 FIFO 取指器中指示下一次 AXI4 读突发连续拉取的命令条数（取自 `cmd_data[7:0]`）；在 `phase1-c-sys` 引入 64×64 位分布式 RAM 预取 FIFO 后，硬件以批量突发模式按固定上限自动预取，并将流中的 `BURST_NEXT` 作为单拍空操作跳过，保持二进制命令流格式向后兼容。

结合 `drivers/dsa_cmd_stream.h` 中的编码函数 `dsa_cmd_encode(op, reg_offset, reg_data)` 与 `npu_cmd_fetcher.sv` 的组合译码逻辑，下表给出 5 条典型 64 位命令字的十六进制编码与逐字段硬件译码结果。

| 指令场景 | 64 位十六进制编码 | `[63:62]` `cmd_op` | `[43:32]` `cmd_offset`（`[43:41]` / `[40:34]` / `[33:32]`） | `[31:0]` `cmd_data` | 硬件译码与内部动作 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| 突发长度前导（37 条配置） | `0xC000_0000_0000_0025` | `2'b11` (`CMD_BURST_NEXT`) | `12'h000`（不参与写译码） | `32'h0000_0025`（十进制 `37`） | `o_reg_wr_valid = 0`；批量预取模式下作为单拍 NOP 跳过，保持流格式兼容 |
| 写 `0x118` 共享存储重分区寄存器（分配 4 块即 32 KiB Scratchpad） | `0x0000_0118_0000_0004` | `2'b00` (`CMD_WRITE_REG`) | `12'h118`（`3'b000` 合法 / `7'h46` / `2'b00`） | `32'h0000_0004`（4 个 8 KiB 存储块） | `cmd_in_range = 1`、`cmd_is_start = 0`；驱动 `o_reg_wr_valid = 1`、`o_reg_wr_idx = 7'h46`、`o_reg_wr_data = 4`，`npu_axil_reg_if` 更新 `cfg_shared_scratch_banks_q` 与 `cfg_shared_scratch_bytes` |
| 写 `NPU_REG_CTRL` 启动硬件卷积层（`START \| PER_CHANNEL \| IRQ_ENABLE \| HW_CONV \| RHS_TILE_PACKED`） | `0x0000_0000_0000_0455` | `2'b00` (`CMD_WRITE_REG`) | `12'h000`（`3'b000` 合法 / `7'h00` / `2'b00`） | `32'h0000_0455`（bit0/2/4/6/10 置 1） | `cmd_in_range = 1` 且 `cmd_offset[8:2] == 7'h00`、`cmd_data[0] == 1`，判定 `cmd_is_start = 1`；驱动 `o_reg_wr_valid = 1` 触发 `calc_start` 与 `npu_busy_q <= 1`，置位 `wait_npu_after_burst_q` 与 `check_npu_err_q`，并将同突发后续命令压入预取 FIFO |
| 显式同步屏障 `WAIT_IDLE` | `0x4000_0000_0000_0000` | `2'b01` (`CMD_WAIT_IDLE`) | `12'h000`（忽略） | `32'h0000_0000`（忽略） | `o_reg_wr_valid = 0`；置位 `wait_npu_after_burst_q <= 1` 与 `check_npu_err_q <= 1`，同突发后续拍入 FIFO，待 `m_axi_rlast` 拍切入 `ST_WAIT_NPU` 并释放 `o_axi_active = 0` |
| 命令流结束 `END` | `0x8000_0000_0000_0000` | `2'b10` (`CMD_END`) | `12'h000`（忽略） | `32'h0000_0000`（忽略） | `o_reg_wr_valid = 0`；在 `ST_R_DATA` 中置位 `end_after_burst_q <= 1` 并于 `m_axi_rlast` 拍完成，或在 `ST_EXEC` 中直接拉高 `o_cmd_done_pulse = 1` 并返回 `ST_IDLE` |

### 批量 AXI4 突发预取、64×64 位分布式预取 FIFO 与 BURST_NEXT 兼容机制

单个算子层通常需要配置 6 至 44 个寄存器：Softmax 层需要写入 6 个寄存器，深度可分离卷积与空间池化层需要写入 24 个寄存器，全连接层与 1×1 逐点直接矩阵乘（`PW_GEMM`）层需要写入 26 个寄存器，普通硬件 im2col 二维卷积层需要写入 37 个寄存器，卷积与残差加法融合层需要写入 33 个（逐点融合）或 44 个（im2col 融合）寄存器。若每条命令独立发起单拍 AXI4 读请求，则每写入 1 个寄存器都将承受完整的读地址握手与 8 周期同步外部存储器读延迟。

最新 `rtl/axi_top/npu_cmd_fetcher.sv` 在模块内部集成了一个 `64 × 64` 位分布式 RAM（LUTRAM，零 BRAM 占用、异步读单拍发射）命令预取 FIFO（`FIFO_AW = 6`、`FIFO_DEPTH = 64`）。提取器在突发准备阶段自动依据 3 项约束取最小值计算合法突发长度 `eff_burst_cmds`：一是剩余未取命令数 `fetch_rem_q`，二是距下一个 4 KiB 地址边界的剩余容量 `max_4kb_cmds`（当 `addr_q[11:9] == 3'b111` 时为 `64 - addr_q[8:3]`，否则为 `64`，遵守 AXI4 不跨 4 KiB 边界规范），三是总线单次突发上限 `MAX_BURST_CMDS`（64 位总线为 64 条，32 位总线为 32 条即 64 拍）。随后提取器发起单次递增突发（`m_axi_arburst = 2'b01`）读事务：

- 在 64 位总线配置（`BUS_WIDTH = 64`）下，每拍传输 8 字节（`m_axi_arsize = 3'b011`），突发长度为 `m_axi_arlen = burst_cmds_q - 1`，当前层命令以直通路径（`r_exec_ok`）每周期写入 1 个内部寄存器；当层尾 `START = 1` 触发 `wait_npu_after_burst_q` 后，同突发内属于下一层的剩余命令字按 `r_push_fifo` 顺次写入预取 FIFO。
- 在 32 位总线配置（`BUS_WIDTH = 32`）下，每拍传输 4 字节（`m_axi_arsize = 3'b010`），突发长度为 `m_axi_arlen = 2 * burst_cmds_q - 1`，硬件通过 32 位低字锁存寄存器 `lo_word_q` 与高低拍指示位 `beat_hi_q` 将相邻两拍拼接为 64 位命令字后再送入直通译码或 FIFO 写入逻辑。

当当前层计算完成并返回 `ST_WAIT_NPU` 时，若预取 FIFO 非空，提取器直接转入 `ST_EXEC` 状态，以每周期 1 条、零 AXI4 读延迟的速率直接从 FIFO 连续下发下一层配置，有效消除跨层取指气泡；同时编译器仍按层保留 `BURST_NEXT` 前导指令，以确保同一份二进制命令流兼容不带预取 FIFO 的精简配置。

### 硬件状态机与资源开销

命令流提取器采用 6 状态有限状态机实现批量预取、直通译码、FIFO 发射与层间同步控制，其状态转移、命令译码与全局反压数据流如下图所示。

![命令流提取状态机与全局反压数据流](figures/cmd_fetcher_backpressure_flow.png)

6 个状态的具体行为如下：

1. `ST_IDLE`：监听来自寄存器接口的启动脉冲 `i_start_pulse`。若命令总数为 0 或基地址未按 8 字节对齐（`|i_base_addr[2:0]` 为真），则直接记录配置错误码 `ERR_BAD_CFG`（`2'b11`）并输出完成脉冲；校验通过后锁存基地址与 `fetch_rem_q`、`exec_rem_q`，清空 FIFO 读写指针，跳转至 `ST_WAIT_NPU`。
2. `ST_WAIT_NPU`：持续监测 `npu_ready_for_fetch` 条件，即加速器处于空闲态（`!i_npu_busy`）、脉动阵列就绪（`i_npu_sa_ready`）、计算引擎 AXI4 主接口空闲（`i_core_axi_idle`）且无挂起启动请求（`!i_npu_start_pending`）。就绪后首先检查上一层是否存在任务执行错误（`check_npu_err_q && i_npu_last_err != 2'b00`），有误则置错误码 `ERR_NPU_TASK`（`2'b01`）并返回 `ST_IDLE`；若预取 FIFO 非空则直接跳转 `ST_EXEC` 执行已缓存命令；若 `fetch_rem_q == 0` 则正常结束；否则进入 `ST_AR_PREP`。
3. `ST_AR_PREP`：锁存经边界裁剪后的突发命令数 `burst_cmds_q`，清空当次突发的等待、结束与总线错误标志，下一周期进入 `ST_AR_REQ`。
4. `ST_AR_REQ`：拉高 `m_axi_arvalid` 发起 AXI4 读地址请求；在 `m_axi_arready` 握手成功后，将 `addr_q` 推进 `burst_cmds_q * 8` 字节、将 `fetch_rem_q` 减去 `burst_cmds_q`，并转入 `ST_R_DATA`。
5. `ST_R_DATA`：逐拍接收读数据，若 `m_axi_rresp != 2'b00` 则锁存总线错误标志 `bus_err_q`；处于 `r_exec_ok` 的命令字直通译码执行并递减 `exec_rem_q`，处于 `r_push_fifo` 的后续命令字写入 64 项 LUTRAM FIFO。当 `m_axi_rlast` 到达时，按总线错误（上报 `ERR_AXI_BUS = 2'b10`）、结束标志、等待加速器空闲、剩余未取命令归零以及继续下一轮突发的优先级完成状态转移。
6. `ST_EXEC`：在无需占用 AXI4 总线的前提下，每周期从预取 FIFO 读出 1 条 64 位命令字送入统一译码逻辑并递减 `exec_rem_q`：遇 `END` 直接完成并返回 `ST_IDLE`；遇 `WAIT_IDLE` 或 `START = 1` 则置 `check_npu_err_q` 并切回 `ST_WAIT_NPU`；若当前拍读空 FIFO，则根据 `fetch_rem_q` 是否归零决定结束或转入 `ST_AR_PREP` 发起下一批突发预取。

由于预取队列采用分布式 RAM 且复用现有内部寄存器写端口，该模块不消耗片上 BRAM；在 Xilinx Artix-7 FPGA 器件综合与布局布线评估中，满足 120 MHz 系统时钟约束而不引入新的关键路径。

### AXI4 总线归属权移交与端到端反压传递机制

在 `rtl/axi_top/npu_axil_top.sv` 中，命令流提取器与计算引擎 DMA 共享同一套内部 AXI4 读通道（`int_m_axi_ar*` 与 `int_m_axi_r*`），写通道（`int_m_axi_aw*`/`w*`/`b*`）则始终直连计算引擎。两套机制共同保障高负载下的零通道争抢与无丢数流控：

1. **`o_axi_active` 总线归属权移交与防死锁约束**：
   - **严格互斥选通**：`npu_cmd_fetcher` 仅在 `ST_AR_REQ` 与 `ST_R_DATA` 两个状态拉高 `o_axi_active`（顶层信号 `cmd_axi_active`），在 `ST_EXEC` 状态同样保持 `o_axi_active = 0`。当 `cmd_axi_active = 1` 时，`npu_axil_top` 将 `int_m_axi_ar*`/`r*` 切换至取指器，同时将送往计算引擎的 `core_m_axi_arready` 与 `core_m_axi_rvalid` 强制清零；当 `cmd_axi_active = 0` 时，读通道完全交还计算引擎 DMA，取指器侧 `cmd_m_axi_arready` 与 `cmd_m_axi_rvalid` 强制清零。此外，外部总线锁定提示 `m_axi_arlock` 由 `(npu_busy || cmd_axi_active)` 共同驱动。
   - **移交前排空检查**：取指器从 `ST_WAIT_NPU` 夺取读通道前，必须满足 `npu_ready_for_fetch = !i_npu_busy && i_npu_sa_ready && i_core_axi_idle && !i_npu_start_pending`。其中 `npu_axi_idle` 监测 `!core_m_axi_arvalid && !m_axi_awvalid && !m_axi_wvalid && !core_m_axi_rready && !m_axi_bready && !core_m_axi_rvalid && !m_axi_bvalid`，确保计算引擎所有在途读写事务已全部归零，不会出现读响应错配到取指器的现象。
   - **启动后即时让权与过渡拍保护**：当取指器在 `ST_R_DATA` 或 `ST_EXEC` 译码到写 `NPU_REG_CTRL[0] = 1`（`cmd_is_start = 1`）或 `CMD_WAIT_IDLE` 时，停止直通执行（`ST_R_DATA` 将同突发剩余拍缓冲至 FIFO 并于 `m_axi_rlast` 拍切回 `ST_WAIT_NPU`，`ST_EXEC` 立即切回 `ST_WAIT_NPU`），释放 `o_axi_active = 0`。与此同时，`npu_axil_top` 在 `calc_start_pulse` 当拍置位 `npu_start_pending_q = 1`（并在启用门控时钟时经历 1 拍 `npu_start_warmup_q` 唤醒），在 `npu_busy` 生效前的过渡窗口持续拉低 `npu_ready_for_fetch`。该双向约束消除了取指器与 DMA 争抢 AXI 通道及读写互等死锁的可能。

2. **外部 AXI4 写反压的端到端逐级传递**：
   当外部 AXI4 互连或 DDR 控制器因带宽饱和拉低 `m_ext_axi_awready = 0` 或 `m_ext_axi_wready = 0` 时，反压信号沿写回链路逐级向上传播直至冻结命令流预取，全链路无数据丢失：
   - **路由与写 DMA 层（`npu_local_sram_router` → `axi_block_dma_arbiter` / `axi_dual_block_dma`）**：外部 `m_ext_axi_awready = 0` 或 `m_ext_axi_wready = 0`（或 8 深度在途写队列满 `wr_q_full = 1`）使路由器拉低 `s_axi_awready` / `s_axi_wready`；DMA 内部两项写数据缓冲 `u_write_data_buffer` 填满后拉低 `wr_src_wready`，经仲裁器输出 `oa_src_wready = 0`（向量写时为 `dw_src_wready = 0`），并维持 `wr_dma_busy = 1`。
   - **写回控制器与残差融合层（`oa_writer` → `npu_fusion_add`）**：`oa_writer` 采样到 `dma_src_wready = 0` 后，在 `S_WRITE` 状态立即拉低 `output_ready`（即 `fuse_out_ready = 0`），同时保持 `oa_calc_over = 0` 与 `o_vce_idle = 0`，阻止顶层产生任务完成事件。`npu_fusion_add` 在 `ST_OUT` 状态收到 `i_out_ready = 0` 后停止递增输出拍计数 `out_beat_q`，维持 `o_fuse_hold_fetch = 1`；若处于旁路模式或 `ST_COLLECT` 缓冲满（`collect_full = 1`），则同步拉低 `o_in_ready`（即 `pk_out_ready = 0`）。
   - **打包器与重量化流水线层（`requant_to_oa_packer` → `vec_requant`）**：打包器内置 1 项 Skid Buffer（`skid_valid_q`），吸收当前在途 1 拍后将 `o_in_ready`（`rq_out_ready`）拉低为 `0`。`vec_requant` 通过 `pipe_advance = !o_out_valid || i_out_ready` 同步冻结全部 7 级计算流水线，同时受 `rq_out_ready = 0` 或 `fuse_hold_fetch = 1` 约束停止发出 `o_fetch_req`，并拉低 `o_s16_quant_ready = 0`；输入侧 `skid_valid_q` 负责兜底吸收此前已发出的 1 周期同步 SRAM 读响应。
   - **结果池与计算阵列层（`ps_result_ring_bridge` → `npu_matrix_engine` → `npu_top`）**：下游停止取数使共享 PS SRAM 环形结果池空闲行数不足，`ps_result_ring_bridge` 拉低 `o_group_ready = 0`（向量通路拉低 `o_dw_ready = 0`）并维持 `o_inplace_busy = 1`。`npu_matrix_engine` 检测到 `i_requant_group_ready = 0`、`i_out_inplace_busy = 1` 或 `!i_oa_calc_over` 后暂停新分块派发，维持 `o_ctrl_sa_ready = 0` 与 `o_controller_done_valid = 0`，使 `npu_top` 保持 `done_valid = 0` 与 `sa_ready = 0`。
   - **寄存器接口与命令流屏障层（`npu_axil_reg_if` → `npu_cmd_fetcher`）**：由于 `npu_done_valid = 0`，`npu_axil_reg_if` 持续维持 `npu_busy_q = 1`；`npu_cmd_fetcher` 因 `i_npu_busy = 1` 阻塞在 `ST_WAIT_NPU`（对应隐式启动屏障或显式 `WAIT_IDLE` 屏障）且保持 `o_axi_active = 0`，直至外部写通道恢复、全部写回数据排空并触发任务完成握手后，才重新进入 `ST_EXEC` 或获取读总线并发起下一批预取。

## NPUC v2 离线编译器架构与指令流预烘焙

尽管硬件命令流提取器降低了推理执行阶段的配置开销，但在初代 NPUC v1 方案中，模型仍以 92 字节逐层描述符数组 `NpuCmdStreamLayerDesc` 的形式封装。在 RV32IM 处理器上执行 `Prepare()` 初始化时，软件运行时仍须逐层完成以下高开销计算：调用双精度浮点运算计算逐通道量化乘数（`QuantizeMultiplier`）、在片上动态分配持久缓冲区并将行主序权重重排为分块布局（`PreparedPackWeights`）、调用定点指数近似函数生成 256 项 Softmax 查找表、在线搜索分块调度参数，以及在内存中逐条拼接 64 位命令字。在无硬件浮点单元的 RV32IM 处理器上，这部分初始化开销消耗数百万至上千万个时钟周期，且增加了 Tensor Arena 的内存占用。

为消除运行期准备阶段的软件计算与额外内存拷贝，系统设计了 NPUC v2 离线编译器（`scripts/models/npuc_compiler.py`），并针对 MNIST CNN（`scripts/models/pack_mnist_cnn_cmd_stream.py`）与 ResNet-8、MobileNetV1（`scripts/models/pack_resnet8_mobilenet_v2.py`）构建了端到端离线打包流程。下图展示了从模型图解析、片上存储器规划、常量预处理到运行期重定位与硬件执行的链路。

![NPUC v2 离线编译与命令流重定位流程](figures/npuc_v2_compiler_flow.png)

### 片上统一静态存储器规划与延迟感知分块求解

NPUC v2 编译器在主机端内置了与硬件架构一致的统一 64 KiB 片上 SRAM（由 8 个 8 KiB 存储块构成）分区规划器与分块调度求解器（`solve_gemm_tiling`），其详细数学模型与数值推导见 [sw_compiler_design.md](sw_compiler_design.md)：

- **片上激活常驻与安全反向重叠**：编译器优先将层间中间特征图分配至片上共享暂存区（Scratchpad，物理基地址 `0xF000_0000`），采用奇偶层互不重叠的乒乓槽位排布；当单层输入与输出尺寸之和超出可用存储块时，启用安全反向重叠排布（例如 MobileNetV1 前段采用 48 KiB 规则保留 6 个存储块作为片上共享暂存区，进入深层特征图尺寸缩小后自动缩减 `scratch_banks` 至 4 块与 3 块，将释放出的存储块归还给部分和缓存）。对于 ResNet-8 的残差分支，编译器支持显式有向无环图槽位编排，将跳跃连接与卷积和残差加法融合层（F1-A）的输入输出锁定在片上共享暂存区内，使上述 3 个典型模型的片外临时缓冲区需求均降至 `0` 字节。
- **逐点卷积直通降级与延迟感知 IS/WS 选择**：对满足 1×1 步长 1 零填充且空间尺寸不变的卷积层，编译器自动旁路硬件 im2col 并降级为 8 位 `PW_GEMM` 直接矩阵乘（单层配置寄存器由 37 个缩减至 26 个）。在 8 KiB 存储块粒度下，求解器固定 `ia_banks = 1`（单个 8 KiB 块已满足 8 块输出环形缓冲上限）并将余量全部分配给 `ps_banks = 8 - scratch_banks - 1`，随后基于 `phase1-c-sys` 修复后的 DIP 重叠预加载周期模型与外部 8 周期同步 RAM 访存模型（WS 256 B 突发、IS 160 B 突发）联合枚举 WS/IS 数据流与复用因子 `R`/`W`。当相邻层的 `scratch_banks` 需求发生变化时，编译器依托前一层 `START = 1` 触发的硬件 `ST_WAIT_NPU` 隐式栅栏，将 `NPU_REG_SHARED_SCRATCH_BANKS` 写指令直接作为前缀寄存器折入下一层的 `BURST_NEXT` 突发序列（而在 `drivers/dsa_cmd_stream.h` 中保留 `dsa_cmd_builder_emit_sram_scratch_banks()` 供手写命令流显式插入 `WAIT_IDLE`）。

### 权重 16×16 分块预打包与量化参数离线预计算

NPUC v2 编译器将原本在 RV32IM 处理器上执行的数值预处理与张量重排操作迁移至离线阶段：

1. **权重 16×16 分块预打包**：`pack_rhs_weights_s8()` 函数将形状为 `[rows, depth]` 的行主序 INT8 卷积核或全连接权重重排为 `[ceil(rows/16), ceil(depth/16), 16, 16]` 的分块布局，对非 16 整数倍的边界通道与深度维补零对齐，并以 16 字节对齐方式写入模型常量块。离线生成的控制寄存器字直接置位 `NPU_CTRL_RHS_TILE_PACKED`，使运行时无需在 Tensor Arena 中另行分配重排后的权重副本。
2. **逐通道 Q31 量化乘数与移位预计算**：`quantize_multiplier()` 函数在主机端复现与 `tflite::QuantizeMultiplier` 逐比特一致的 IEEE-754 尾数拆分与舍入逻辑，将每层每个输出通道的有效缩放比例转换为 32 位 Q31 定点乘数数组与移位数组，并按 16 字节对齐追加至常量块。
3. **Softmax 256 项 Q0.31 查找表预计算**：`populate_softmax_vce_table()` 函数在主机端复现 `gemmlowp` 风格的定点指数多项式近似与桶形移位累乘算法（`Q5.26` 至 `Q0.31` 转换），为向量计算引擎离线生成 256 项 INT32 指数查找表（占用 `1,024` 字节），并按 4 字节对齐追加至常量块。
4. **残差融合寄存器编码**：对于卷积与残差加法融合层（`LAYER_CONV_ADD_FUSED`），编译器离线完成 3 路移位参数与零点偏移的位域拼接，生成包含 7 个融合控制寄存器的连续写序列；并在紧随其后的非融合算子前缀中自动折入 `NPU_REG_FUSE_CTRL = 0` 指令关闭融合通道。

### 模型常量块拼接、NpuCmdReloc 紧凑重定位与快速执行路径

离线编译完成后，NPUC v2 将预打包权重、偏置、量化参数、Softmax 查找表与预烘焙命令流整合在同一个模型常量张量（`npu_const_blob`）中，并通过双层头部结构与 8 字节紧凑重定位表实现零解析加载，数据结构定义位于 `drivers/tflm/npu_cmd_stream_op.h`：

- **`NpuCmdStreamPlanHeaderV2`（32 字节）**：存放在 TFLite 自定义算子 `NPU_CMD_STREAM` 的 `custom_options` 字段中。其前 16 字节与 v1 头部兼容（依次为魔数 `0x4E505543`、版本号 `2`、网络层数 `num_layers`、片外临时缓冲区字节数 `scratch_bytes`），后 16 字节记录常量块内部尾部的偏移量 `blob_header_off`、总命令条数 `num_cmds`、重定位条目数 `num_relocs` 及能力标志 `flags`（包含统一静态存储启用位与权重分块预打包位）。
- **`NpuCmdStreamBlobHeaderV2`（32 字节）**：按 8 字节对齐拼接在常量数据末尾，记录校验魔数、版本号、层数、命令数、重定位数、相对本头部的重定位表偏移 `reloc_off`、命令流偏移 `cmd_off` 及片外临时缓冲区大小。其后紧跟 `NpuCmdReloc[num_relocs]` 与 `uint64_t cmd_words[num_cmds]`。
- **`NpuCmdReloc`（8 字节）**：每条重定位记录包含 4 个紧凑字段，即目标命令在命令流中的下标 `uint16_t cmd_idx`、重定位类别 `uint8_t target_kind`、1 字节保留位 `reserved` 以及相对目标基地址的 32 位字节偏移量 `uint32_t offset`。重定位类别分为 4 种：`kRelocGraphIn (0)`（图输入张量）、`kRelocGraphOut (1)`（图输出张量）、`kRelocWeightsBlob (2)`（常量块内权重、偏置、量化参数或查找表）以及 `kRelocScratchArena (3)`（片外临时缓冲区）。凡分配在片上共享暂存区（`0xF000_0000 + offset`）的中间激活地址均在编译阶段直接固化在命令字低 32 位中，无需产生重定位条目。

在运行期，`drivers/tflm/npu_cmd_stream_op.cc` 中的 `PrepareV2()` 函数检测到版本号为 2 后直接进入快速路径：校验双层头部一致性，按需分配片外临时缓冲区（当全部中间激活驻留片上时分配 `0` 字节）与 8 字节对齐的命令流缓冲区，调用单次 `memcpy` 拷贝预烘焙命令流，随后单遍扫描 `NpuCmdReloc` 表。对于 `kRelocWeightsBlob` 与 `kRelocScratchArena` 条目，函数立即调用 `dsa_cmd_patch_data()` 将运行时基地址与偏移量之和回填至对应命令字的低 32 位；对于 `kRelocGraphIn` 与 `kRelocGraphOut` 条目，则将其登记至 `OpData` 中的修补列表（最多支持 8 处输入与 8 处输出修补点）。

在推理调用阶段，系统除标准 `Eval()` 入口外，还在 `drivers/tflm/npu_cmd_stream_op.h` 与 `npu_cmd_stream_op.cc` 中新增了单算子快速执行路径 `TryInitFastInvoke()` 与 `FastInvoke()`：当确认子图 0 仅包含单个已准备的 `NPU_CMD_STREAM` 自定义算子时，调用方直接持有 `FastInvokeHandle` 绕过 `MicroInterpreter::Invoke()` 的外层图调度开销，仅在本次输入或输出张量地址与上次缓存地址不同时通过 `PatchAddressesIfChanged()` 修补对应基地址，随后执行单次 `dsa_cmd_stream_execute()` 启动硬件命令流提取器完成整网推理。

## 实测性能与运行时内存开销对比

在 8 周期 AXI4 同步外部存储器仿真环境下，针对 MNIST CNN、ResNet-8 与 MobileNetV1 三个代表性模型，对 NPUC v1（运行期片上准备）与 NPUC v2（离线编译加紧凑重定位）的总周期数、初始化周期、单次推理执行周期、内存占用及当前最新编译产物规模进行了对比，结果如下表所示。其中，ResNet-8 与 MobileNetV1 的输出张量分别通过了预期 FNV-1a 校验哈希 `0x700b354c` 与 `0x7e436801` 的零最低有效位（0-LSB）逐比特一致性验证。

| 模型名称 | NPUC v1 总周期 | NPUC v2 总周期 | 端到端总周期加速比 | v1 / v2 单次推理周期（`invoke`） | v2 初始化周期（`init`） | 最新 v2 命令数与重定位数 | 内存与校验结果 |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| MNIST CNN（7 层） | 9,169,732 | 2,156,014 | 4.25x | 29,894 / 29,115 | 未单独剥离（含 TFLM 框架启动） | 189 条（1,512 字节） / 20 条（160 字节） | Arena 由 66,388 字节降至 2,900 字节（缩减 22.9x） |
| ResNet-8（12 层，含 Conv+Add 融合） | 17,068,449（动态分区） / 17,732,082（32 KiB + 32 KiB 分区） | 692,051 | 24.66x / 25.62x | 182,755 / 182,770 对比 198,346 | 31,585 | 430 条（3,440 字节） / 42 条（336 字节） | 哈希 `0x700b354c`，0-LSB 误差通过 |
| MobileNetV1（30 层，48 KiB 安全重叠） | 14,865,452 | 1,205,027 | 12.34x | 436,691 / 471,120 | 70,544 | 777 条（6,216 字节） / 114 条（912 字节） | 哈希 `0x7e436801`，0-LSB 误差通过 |

实测数据与编译产物统计表明，硬件命令流提取器与 NPUC v2 离线编译的协同设计降低了初始化延迟与运行时内存占用：

1. **端到端总周期缩短**：在 RV32IM 处理器上消除运行期浮点量化计算、权重分块重排与命令流动态合成后，ResNet-8 的初始化阶段降至 `31,585` 周期，端到端总周期由 `17,068,449`（动态分区）和 `17,732,082`（32 KiB + 32 KiB 分区）降至 `692,051`，分别获得 `24.66x` 与 `25.62x` 的端到端加速；MobileNetV1 的初始化阶段降至 `70,544` 周期，总周期由 `14,865,452` 降至 `1,205,027`，加速比达到 `12.34x`；包含 TFLM 框架初始化的 MNIST CNN 总周期由 `9,169,732` 降至 `2,156,014`，加速比为 `4.25x`。
2. **运行时内存占用下降**：由于权重在离线阶段已完成 16×16 预打包且中间特征图全部驻留于 64 KiB 片上共享暂存区，MNIST CNN 的 TFLM Tensor Arena 占用从 v1 的 `66,388` 字节降至 v2 的 `2,900` 字节，缩减倍数为 `22.9x`，且 ResNet-8 与 MobileNetV1 的片外临时缓冲区需求均为 `0` 字节。
3. **命令流与重定位表进一步紧缩**：引入 `PW_GEMM` 逐点直通降级与前缀重分区折入后，包含 30 个算子层的 MobileNetV1 预烘焙命令流由 924 条缩减至 `777` 条（`6,216` 字节），配套 `NpuCmdReloc` 重定位表占 `912` 字节（114 条记录）；ResNet-8 命令流缩减至 `430` 条（`3,440` 字节）与 `336` 字节重定位表（42 条）。由于片上共享暂存区地址在离线阶段直接固化，重定位表仅需覆盖权重常量与图边界张量，在保持单次推理吞吐的同时减少了运行期软件介入。
