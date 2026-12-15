# 统一量化运算与写回流水线架构

## 1. 输出流水线结构与模块组织

`npu_output_pipeline` 将矩阵计算结果、深度可分离卷积结果、4 通道倒数平均池化结果以及写回残差融合统一组织为五级协同通路：`ps_result_ring_bridge`（共享部分和（PS）SRAM 统一结果池与深度可分离卷积（DW）直通队列）-> `vec_requant`（主动窄 Fetch 七级量化流水线）-> `requant_to_oa_packer`（无 BRAM 单拍打包与 Skid 缓冲）-> `npu_fusion_add`（F1-A 写回流式残差融合，未启用时零周期旁路）-> `oa_writer`（GEMM 与 VCE 2D 统一写回控制）。统一写回桥、双引擎共享重量化与 F1-A 写回融合架构及详细交互微架构如下图所示（可编辑源文件位于 `figures/ps_bridge_requant_f1a_arch.drawio` 与 `figures/requant_matrix_vce_interaction.drawio`）。

![统一写回桥、双引擎共享重量化与 F1-A 写回融合架构](figures/ps_bridge_requant_f1a_arch.png)

![量化数据通路与矩阵引擎及 VCE 交互微架构](figures/requant_matrix_vce_interaction.png)

### 矩阵部分和流与 VCE 结果流的双源多路选择

`npu_output_pipeline.sv` 在任务配置与执行阶段通过严格互斥的硬件多路选择，将矩阵部分和流（`ps_result_ring_bridge.sv`）与向量引擎结果流（`vector_subsystem.sv`）汇聚至同一套 4 通道重量化流水线：

1. **矩阵 GEMM/Conv2D 与 VCE 空间算子源仲裁**：在 `ps_result_ring_bridge.sv` 内部由 `i_dw_enable` 选择上游数据源。矩阵任务期间，桥接器从 Shared PS SRAM 4-Bank 环形区（或 WS 原地覆写 RLE 段队列、IS 4-Bank 转置槽位）按拍读出 128 位（4 × INT32）数据；VCE `DW_CONV_2D` 及 Phase 1-B 4 通道倒数 `AVGPOOL_S8` 任务期间，桥接器选择内部两项寄存器直通队列 `dw_q_acc_q[2][16]`（旁路 Shared PS SRAM）并同步透传 `o_dw_param_we` 将逐通道参数写入 `vec_requant` 双槽表。两类源流共用同一组主动窄 Fetch 握手接口（`o_fetch_avail`、`i_fetch_req`、`o_fetch_grant` 与 1 拍延迟对齐的 `o_fetch_rsp_data[0..3]`、`o_fetch_rsp_is_dw`），由 `vec_requant.sv` 统一消费。
2. **4 路并行 `ADD_S8`/`ADD_S16` 与 F1-A 残差融合输入选择**：在 `npu_output_pipeline.sv` 顶层，`i_vec_add_*` 并行复用口按 `i_run_vector` 静态切换来源（`vec_add_value_mux[i] = i_run_vector ? i_vec_add_value[i] : fuse_vec_add_value[i]`，乘数、移位、零点与限幅同步切换）。独立向量任务（`i_run_vector = 1`）时由 `vector_subsystem.sv`（含 64 位对齐突发单元 `vector_add_s8_burst`）直接驱动；矩阵融合任务（`i_run_vector = 0` 且 `i_fuse_add_en = 1`）时由 `npu_fusion_add.sv` 分三阶段时分复用，在 `vec_requant.sv` 内经 4-Lane 多源输入多路器（`i_vec_add_en`）接入七级流水。
3. **Lane 0 独享宽模式与标量旁路及非量化直通**：VCE 16 位空间路径（`i_s16_quant_*`，64 位累加值与 Q15 乘数）与标量旁路（`i_vec_scalar_*`，支持 8 位随机舍入）在互斥协议下仅复用 Lane 0，避免其余 3 个通道例化宽位乘法与随机舍入逻辑；无需重量化的 MaxPool 与非量化向量算子则在 `vector_subsystem.sv` 内经 `vector_banked_writeback` 直接请求共享写 DMA，完全旁路 `vec_requant` 与 `oa_writer`。

```mermaid
flowchart LR
    G["GEMM 最终累加行"] --> B["ps_result_ring_bridge\nShared PS SRAM 环形区 + IS 转置"]
    D["VCE DW / 4路 AvgPool 结果"] --> B
    B -->|"主动窄 Fetch\n4 路 × 32 位"| Q["vec_requant\n两级输入寄存 + 7 级量化通道"]
    Q -->|"4 路 S8 / S16"| P["requant_to_oa_packer\n64 位打包 + 1 项 Skid"]
    P --> F["npu_fusion_add\nF1-A 残差融合 / 0 周期旁路"]
    F -->|"复用 i_vec_add_*"| Q
    F --> W["oa_writer\nGEMM + VCE 统一 DMA 写回"]
```

当前实现已移除原 16 宽内部 `requant_group_buffer` 与 16 宽 DW 阻塞缓存，将阵列尺寸 `SIZE`（`VLEN`）与量化并行度 `p_compute_lanes` 解耦。`npu_top` 在 `SIZE >= 4` 且为 4 的倍数时默认配置 `REQUANT_COMPUTE_LANES = 4`，`npu_output_pipeline` 取 `p_eff_compute_lanes = min(REQUANT_COMPUTE_LANES, BUS_WIDTH/8)`（64 位总线默认 4 路，对齐 Shared PS SRAM 单 bank 128 位读宽）。

| 文件 | 职责 |
|---|---|
| `rtl/npu/top/npu_output_pipeline.sv` | 桥接、量化、打包、F1-A 融合与写回的顶层互连，以及 `i_vec_add_*` 与 `fuse_hold_fetch` 仲裁 |
| `rtl/npu/writeback/ps_result_ring_bridge.sv` | Shared PS SRAM 环形结果池、并发水位线、IS 4-bank 循环转置、WS 原地覆写 RLE 段队列与 DW 两项直通队列 |
| `rtl/npu/writeback/requant/vec_requant.sv` | 参数装载、主动窄 Fetch 调度、两级输入寄存、共享边界移位链、多客户端通道复用与窄流输出 |
| `rtl/npu/writeback/requant/requant_compute_lane.sv` | 单通道 INT8/INT16/NMSIS 宽模式量化运算、有效位控制与 Lane 0 标量旁路 |
| `rtl/npu/writeback/requant/requant_shared_multiplier.sv` | 共享四路 16 位部分积乘法器（3:2 CSA 与 32/16 或 16/16/16 进位选择加法器），支持 32×32 与 NMSIS 48×16 |
| `rtl/npu/writeback/requant/requant_shift_pipeline.sv` | 粗（32/16/8 位）与细（4/2/1 位）两级算术右移、向最近偶数舍入（Round-to-Nearest-Even）及可选 Lane 0 八位随机舍入 |
| `rtl/npu/writeback/requant_to_oa_packer.sv` | 无 BRAM 实时打包/拆分与 1 项输出 Skid 缓冲，切断写回组合反压链 |
| `rtl/npu/writeback/npu_fusion_add.sv` | F1-A Conv2D + `ADD_S8` 写回流式残差融合模块（未启用时零周期组合旁路） |
| `rtl/npu/writeback/oa_writer.sv` | GEMM 与 VCE 2D 统一 DMA 写回控制，并向 `npu_fusion_add` 提供分块几何信息 |
| `rtl/npu/writeback/requant/requant_pkg.sv` | 参数预处理函数（`requant_prepare_multiplier`、`requant_prepare_amount`）与公共流水延迟常量 |
| `rtl/npu/writeback/writeback_helpers.sv` | 写回比较器、分组行差值、末块/末组判定与舍入加法等辅助子模块 |

## 2. `ps_result_ring_bridge` 桥接机制与面积瘦身

`ps_result_ring_bridge` 承担上游矩阵累加器、VCE `DW_CONV_2D` / 4 通道倒数 `AVGPOOL_S8` 与下游 `vec_requant` 之间的数据池化、转置和速率解耦：

1. **GEMM 写入与共享 SRAM 仲裁**：GEMM 最终累加行（`i_gemm_valid`、`i_gemm_tile_done`、`i_gemm_data[p_size]`）写入 4-bank × 128-bit 1R1W Shared PS SRAM 的顶部环形区（`i_ring_base_addr`，默认深度 `p_ring_rows = 64` 行）。上游 `ps_buffer` 与 `vector_shared_store` 拥有更高的端口优先级，桥接器通过 `i_ram_wr_busy` 与 `i_ram_rd_busy` 让出访问，并将晚到的 `i_ram_rd_busy` 后置到 `o_fetch_grant` 与 `o_ram_rd_en` 的末级选择。
2. **WS 线性模式与原地覆写 RLE 段队列**：WS 模式按行写入环形区；当上游启用原地覆写（`i_gemm_inplace_valid`、`i_gemm_inplace_addr`）时，桥接器使用 8 项行程编码（RLE）段队列（`seg_base_q`、`seg_start_ptr_q`、`seg_end_ptr_q`）记录连续物理地址段，取代 64×12 位逐行地址表。水位线 `free_rows_q`、`ws_non_empty_q`、`ws_rd_inplace_q`、`ws_seg_ready_q` 及 `inplace_busy_q` 均在同拍预计算并寄存，为上游提供 `o_group_ready` 与 `o_inplace_busy`。
3. **IS 4-bank 循环转置模式**：IS 模式写入时按行号低两位对四个 128 位 bank 循环交错（`g_ram_wr_rot` 显式 4:1 `case` 旋转），整块写满后置位 `is_slot_ready_q`。读出时四 bank 并发使能（`4'b1111`），单拍无冲突读出转置后的 4 路列元素，当前读槽位的基址（拆分为低 4 位、高位与高位加一）及末行号均预寄存以缩短地址到 BRAM 使能路径。
4. **VCE 两项直通队列与参数直装**：VCE `DW_CONV_2D` 与 4 通道倒数 `AVGPOOL_S8` 的结果不写入 Shared PS SRAM，而是进入桥接器内部独立的两项寄存器队列（`dw_q_acc_q[2][p_size]` 及 `tag/mask/offset/min/max/count`），消除与 `vector_shared_store` 的端口争用。接收请求时，`o_dw_param_we` 与 `o_dw_param_wr_slot` 将该槽位的逐通道 `(mul, right)` 参数直接装入 `vec_requant` 双槽参数缓存（槽 0 复用 `ws_mul_q`/`ws_amt_q`，槽 1 使用 `dw_mul_slot1_q`/`dw_amt_slot1_q`）；同时桥接器维护 `dw_tag_addr_q[2]` 与 `dw_tag_cnt_q[2]`，供 `oa_writer` 按 1 位 `i_dw_lookup_tag` 组合查表获取目标写回地址与有效列数。
5. **主动窄 Fetch 握手协议**：桥接器通过 `o_fetch_avail`、`o_fetch_is_dw`、`o_fetch_dw_count` 指示可读数据；`vec_requant` 给出 `o_fetch_req`、`o_fetch_row_sel[3:0]`、`o_fetch_batch_sel[1:0]`、`o_fetch_row_done` 与 `o_fetch_tile_done`。握手成功（`o_fetch_grant`）后的下一周期，桥接器输出与同步 SRAM 1 拍读延迟对齐的 `o_fetch_rsp_valid`、`o_fetch_rsp_data[p_compute_lanes]`、`o_fetch_rsp_is_dw` 及 VCE 边带元数据（`o_dw_meta_*`）。WS 与 DW 在每行末拍推进读指针，IS 模式在整块末拍释放分块槽位。

### `ps_result_ring_bridge` 面积与逻辑级数瘦身（提交 `c70e4e3f`）

为压缩写回桥在 Artix-7 上的交叉开关 LUT 开销与关键路径深度，提交 `c70e4e3f` 对 `rtl/npu/writeback/ps_result_ring_bridge.sv` 实施了四项结构化瘦身，并在 Verilator SoC 端到端回归中保持 0-LSB 精度与 0 周期回退（MNIST `28,562` 周期、ResNet-8 `183,764` 周期、MobileNetV1 `422,216` 周期）：

| 指标 | 瘦身前 | 瘦身后 | 变化幅度 | 对应 RTL 电路机制 |
| --- | ---: | ---: | ---: | --- |
| LUT6 数量 | 1,207 | 815 | -32.5% | IS 读路径先提取 4 组 `is_bank_word[b]` 再做 4:1 旋转；合并 `g_lane8` 单级 6 输入输出多路器；移除死本地 fallback RAM 与死 8 通道 IS 缓存 |
| MUXF7 原语数 | 28 | 14 | -50.0% | 消除 4 组独立 16:1 交叉开关；`g_ram_wr_rot` 将 `wr_bank_rot`（`(* keep = "true" *)`）显式展开为 4:1 `case` 旋转 |
| 最大逻辑级数 `max_lvl` | 11 | 8 | -3 级 | 在 `case ({is_slot_push, is_slot_pop})` 内直接展平计算 `is_free_slots_eff_n`；8 通道输出中 IS 模式高 4 路恒为 0，单级 LUT6 直接收敛 |

1. **显式 4:1 写旋转（`g_ram_wr_rot`）**：将 4 个 128 位 bank 的写数据旋转控制 `wr_bank_rot` 标记保留并按 `case (wr_bank_rot)` 显式映射为 4:1 选择，避免综合器将其展开为多层宽多路器树。
2. **IS 读路径因式分解（`is_bank_word`）**：在进入 4 通道列旋转前，先按 `rsp_is_sub_q` 从 4 个 128 位 bank 各提取 1 个 32 位字 `is_bank_word[b] = ram_rd_data_eff[b][rsp_is_sub_q*32 +: 32]`（4 × 32 LUT6），再对 4 个 32 位字执行 4 路循环旋转 `is_bank_word[2'(rsp_is_g_q + 2'(lane))]`（4 × 32 LUT6），将原本 4 组独立 16:1 交叉开关压缩为两级紧凑 4:1 结构。
3. **单级 LUT6 输出多路合并（`g_lane8`）**：在 WS/IS/DW 三模式输出选择中，利用 IS 模式高 4 路恒为 0 的不变量，将 6 个输入信号（`dw`、`is`、`bank[0]`、`dw_data`、`bank1`、`bank3`）压缩进单级 LUT6。
4. **水位线展平与死逻辑清理**：在 `case ({is_slot_push, is_slot_pop})` 分支内直接生成 `is_free_slots_eff_n`，消除增减串联逻辑；同时清理未使用的本地 fallback RAM 与 4 通道配置下关闭的 8 通道 IS 缓存逻辑。

## 3. `vec_requant` 两级输入寄存、面积瘦身与时序设计

为满足 Artix-7 120 MHz 时序收敛并压缩量化流水线面积，`vec_requant` 在共享 SRAM 读响应与七级量化乘法器之间建立了明确的两级输入寄存边界，并在提交 `c1a7397f` 中实施了全流水线的寄存器复位与算术结构瘦身：

1. **第一级：响应对齐参数与元数据寄存（`i_fetch_grant` 边沿）**：在 `o_fetch_req && i_fetch_grant` 边沿，`vec_requant` 采样并寄存 `rsp_gemm_mask_q`、`rsp_row_last_q`、`rsp_s16_q`、`rsp_use_is_bank_q` 以及 WS/DW/逐张量参数 `rsp_ws_mul_q`、`rsp_ws_amt_q`；当 `VLEN == 2 * p_compute_lanes`（如 16/8 配置）时，启用专用 2-bank 参数选择逻辑 `g_rsp_ws_2bank` 消除宽索引多路器；IS 逐通道模式同时触发 `p_compute_lanes` 个同步读 `regfile` 参数 bank（`u_is_mul`、`u_is_amt`，`p_sync_read=1'b1`）。下一周期 `i_fetch_rsp_valid` 到达时，数据与对应通道的乘数、移位量、掩码、零点及激活上下限已在同拍就绪。
2. **第二级：两项全寄存输入缓冲（`in_buf_*_q` 与 `skid_*_q`）**：所有到达的响应拍（`i_fetch_rsp_data`、`rsp_mul_eff`、`rsp_amt_eff`、`rsp_mask_eff`、`rsp_offset_eff`、`rsp_min_eff`、`rsp_max_eff` 及行末/格式/DW 标签）均先写入两项全寄存输入缓冲，不经过任何从 BRAM 读口（`DOADO`）直连乘法器 `u_product` 的组合旁路：
   - 正常推进（`in_buf_take = !in_buf_valid_q || pipe_advance`）时，若 `skid_valid_q` 有效则由 `skid_*_q` 补位至 `in_buf_*_q`（若同拍有新响应到达则存入 `skid_*_q`），否则直接将新响应写入 `in_buf_*_q`。
   - 下游反压（`!in_buf_take`）时，已在途的 1 拍 SRAM 读响应由 `skid_*_q` 无损吸收；同时 `o_fetch_req` 受 `!skid_valid_q && pipe_advance` 门控，立即暂停新请求发射。
   - 送入七级量化通道 `u_lane` 的 `in_beat_*` 全部由本地头槽寄存器 `in_buf_*_q` 直接驱动。
3. **无异步复位 `SRL16E` 映射与 `FDCE` 削减（提交 `c1a7397f`）**：
   - `vec_requant.sv` 将纯配置载荷寄存器（`pt_multiplier_r`、`pt_shift_r`、`activation_min/max_r`、`dst_offset_r`、`k_r`、`last_*_r`）、参数 DMA 加载地址与计数器（`rd_beats_cnt`、`cmd_base_addr_r`、`load_offset`）、分块坐标（`tile_row`、`tile_col`、`reuse_group_base_row_q`）以及响应参数寄存（`rsp_ws_mul_q`、`rsp_ws_amt_q`）全部移入无异步复位 `always_ff @(posedge clk)` 块。
   - 边带元数据移位链（`pipe_s16_q`、`pipe_row_last_q`、`pipe_is_dw_q`、`pipe_dw_tag_q`、`pipe_mask_q`）以及 `requant_compute_lane.sv` 中的 `lane_enable_q`、`s8_q`、`s16_q` 去除异步复位，使移位链自动推断为 `SRL16E` 并削减 `FDCE` 控制集扇出。
4. **算术路径拆分与控制预归约**：在 `requant_shared_multiplier.sv` 中，标准量化通道（`p_enable_wide == 0`）采用 **32/16 进位选择加法器**（`g_cpa_32_16`，8 个 `CARRY4`，逻辑深度不超过 12），将重复计算的高位副本宽度缩减至 16 位；仅宽模式 Lane 0（`p_enable_wide == 1`）保留 **16/16/16 进位选择加法器**（`g_cpa_16x3`，4 个 `CARRY4`，深度不超过 10）以承接 48×32 宽乘法。Lane 0 的标量旁路限幅（`g_scalar_clamp_csa`）采用 3:2 CSA 与 12/12/11 进位选择并行完成上下界比较。出口侧 `requant_to_oa_packer` 再提供 1 项输出 Skid 缓冲，与 `vec_requant` 输入两级寄存共同隔离上下游反压。

## 4. 多客户端复用与七级量化流水线

`vec_requant` 实例化 `p_compute_lanes` 个 `requant_compute_lane`，并配置 `p_delayed_parameters=1'b0` 与 `p_external_bounds=1'b1`（偏移与激活上下限由 `vec_requant` 内部的共享移位链 `ser_offset_pipe_q`、`ser_min_pipe_q`、`ser_max_pipe_q` 统一传递，避免各通道重复寄存）。以下五类客户端在互斥协议下复用同一组量化硬件：

| 客户端 | 复用通道 | 接口与数据路径说明 |
|---|---|---|
| GEMM / Conv2D（WS/IS） | 全部 `p_compute_lanes` 路 | 主动 Fetch 自 `ps_result_ring_bridge`，支持逐张量与逐通道、INT8 与 INT16 |
| VCE `DW_CONV_2D` 与 4 通道倒数 `AVGPOOL_S8` | 全部 `p_compute_lanes` 路 | 主动 Fetch 自桥接器 DW 两项直通队列，复用 `ws_mul_q/ws_amt_q` 槽 0 与 `dw_mul_slot1_q/dw_amt_slot1_q` 槽 1 |
| 共享 S16 标量宽模式 | 仅 Lane 0（`ENABLE_S16=1`） | 通过 `i_s16_req_*` / `o_s16_rsp_*` 处理 NMSIS 64 位宽累加值、Q15 系数及范围合法性检查 |
| VCE 标量旁路 | 仅 Lane 0 | 通过 `i_vec_scalar_*` 复用 64 位乘积抽头、纯移位模式、8 位随机舍入（`i_vec_scalar_sr_en`）及 3:2 CSA 并行限幅 |
| 并行 `ADD_S8` / `ADD_S16` 与 F1-A 写回融合 | 全部 `p_compute_lanes` 路 | 通过 `i_vec_add_*` 输入并返回 `o_vec_add_rounded` 与 `o_out_s8`/`o_out_s16`；在 `npu_output_pipeline` 中按 `i_run_vector` 在 `vector_engine` 与 `npu_fusion_add` 间静态切换 |

`requant_pkg::REQUANT_LATENCY` 为 7，单通道 `requant_compute_lane` 的七个使能边沿分工如下：

| 使能边沿 | 运算与子模块 |
|---|---|
| 1 至 3 | `requant_shared_multiplier` 锁存操作数、计算四路 16 位部分积、经 3:2 CSA 与 32/16（或 Lane 0 16/16/16）进位选择加法器形成有符号 64 位乘积 |
| 4 至 5 | `requant_shift_pipeline` 执行粗移位（32/16/8 位）与细移位（4/2/1 位），输出 34 位有符号商与最近偶数（或随机舍入）增量 |
| 6 | `requant_round_add` 完成 35 位商、输出零点偏移与舍入增量求和并寄存至 `rounded_q`（同时导出 `o_rounded` 供 `ADD_S8` 阶段 0/1 使用） |
| 7 | 比较 `active_min`/`active_max` 与 INT8/INT16 精度上下限，寄存裁剪结果 `o_s8`/`o_s16`（无效尾部通道及宽模式错误清零） |

流水线每个使能周期可接收一拍数据。`i_en` 为零时数据、有效位和掩码共同冻结；复位或 `i_clear` 清空有效状态。INT16 输出模式固定使用零输出偏移。

### 4-Lane Q31 定点重量化原理

针对 TFLM 与 CMSIS-NN 整数推理语义，矩阵阵列或 VCE 累加器在完成乘加并加上 INT32 偏置后得到 32 位有符号累加值 $x \in [-2^{31}, 2^{31}-1]$。设实数有效缩放因子 $M = M_0 \cdot 2^{s}$（其中 $M_0 \in [0.5, 1)$，$s \le 0$ 为右移指数），软件以有符号 Q31 定点整数 $q_{\mathrm{mul}} = \mathrm{round}(M_0 \cdot 2^{31}) \in [2^{30}, 2^{31}-1]$ 与移位参数 `shift` $= s$ 下发配置，硬件经 `requant_pkg::requant_prepare_amount` 将 INT8 输出模式的总算术右移位数预处理为：

$$
\mathrm{amount} = 31 - \mathrm{shift} \in [0, 64]
$$

4 个并行 `requant_compute_lane` 在 7 个使能周期内逐级完成以下定点变换：

1. **Q31 定点乘法（Stage 0 至 Stage 2）**：`requant_shared_multiplier` 将 32 位有符号累加值 $x$ 与 32 位 Q31 乘数 $q_{\mathrm{mul}}$ 拆分为四路 16 位部分积（映射到 FPGA `DSP48E1`），经 3:2 压缩器（CSA）与 32/16（或 16/16/16）进位选择加法器求和得到精确 64 位有符号乘积 $P = x \cdot q_{\mathrm{mul}}$。
2. **两级算术右移与向最近偶数舍入（Stage 3 至 Stage 4）**：`requant_shift_pipeline` 在乘积低位补入 2 位保护/粘滞占位（`coarse_s0 = {P, 2'b00}`），先按 `amount[5:3]` 执行粗移位（32/16/8 位）并检出高位溢出，再按 `amount[2:0]` 执行细移位（4/2/1 位），每次移位均将舍弃位按位或归约至最低有效位（粘滞位 `sticky = fine_s3[0]`），次低位为保护位 `guard = fine_s3[1]`，高位 `fine_s3[35:2]` 为 34 位有符号商 $q$（最低位 `lsb = fine_s3[2]`）。非清零时向最近偶数舍入增量按逻辑式 `inc = guard && (sticky || lsb)` 生成。
3. **输出零点偏移与饱和钳位（Stage 5 至 Stage 6）**：`requant_round_add` 通过 35 位原生加法器计算 $y_{\mathrm{round}} = q + \mathrm{dst\_offset} + \mathrm{inc}$ 并寄存至 `rounded_q`；末级比较 `rounded_q` 与激活区间 `[act_min, act_max]` 及 INT8 表示范围 `[-128, 127]`，输出饱和钳位后的 8 位有符号结果 `o_s8`。

### INT32 至 INT8 逐步数值算例

设某卷积输出通道配置逐通道量化参数为：Q31 乘数 $q_{\mathrm{mul}} = 1{,}503{,}238{,}554$（`0x5999_999A`，对应实数 $M_0 \approx 0.7000000002$），移位参数 $\mathrm{shift} = -7$（有效缩放因子 $M = M_0 \cdot 2^{-7} \approx 0.00546875$），输出零点 $\mathrm{dst\_offset} = -12$，激活限幅区间为 `[-128, 127]`。预处理得总右移位数 $\mathrm{amount} = 31 - (-7) = 38 = 32 + 6$（粗移位 `amount[5:3] = 3'b100` 即 32 位，细移位 `amount[2:0] = 3'b110` 即 4 + 2 = 6 位）。

下表给出正常舍入通道（例 A：原始乘加和 `14920`、偏置 `-320`）与正向饱和钳位通道（例 B：原始乘加和 `36000`、偏置 `500`）在硬件流水线中的逐级位精确演算过程：

| 流水阶段 | 运算步骤与硬件模块 | 例 A（正常范围 + 舍入进位） | 例 B（正向饱和钳位对照） |
| --- | --- | --- | --- |
| 阵列输入 | 原始乘加和 + INT32 偏置（`compute_core`） | $14920 + (-320) = 14600$ | $36000 + 500 = 36500$ |
| Stage 0 至 2 | Q31 定点乘 $P = x \cdot q_{\mathrm{mul}}$（`requant_shared_multiplier`） | $14600 \times 1503238554 = 21{,}947{,}282{,}888{,}400$（`0x0000_13F6_0000_16D0`） | $36500 \times 1503238554 = 54{,}868{,}207{,}221{,}000$（`0x0000_31E7_0000_3908`） |
| Stage 3 | 粗移位 32 位 + 粘滞位归约（`requant_shift_pipeline`） | 高 32 位为 `5110`（`0x13F6`），低 32 位非零故粘滞位置 1 | 高 32 位为 `12775`（`0x31E7`），低 32 位非零故粘滞位置 1 |
| Stage 4 | 细移位 6 位 + 向最近偶数舍入判定（`requant_shift_pipeline`） | $5110 = 79 \times 64 + 54$，商 $q = 79$（`lsb=1`），`guard=1`、`sticky=1` $\Rightarrow \mathrm{inc}=1$ | $12775 = 199 \times 64 + 39$，商 $q = 199$（`lsb=1`），`guard=1`、`sticky=1` $\Rightarrow \mathrm{inc}=1$ |
| Stage 5 | 加输出零点与舍入增量（`requant_round_add`） | `rounded_q` $= 79 + (-12) + 1 = 68$（实数参考值 $67.843750$） | `rounded_q` $= 199 + (-12) + 1 = 188$（实数参考值 $187.609375$） |
| Stage 6 | 激活区间与 INT8 饱和钳位（`requant_compute_lane`） | $68 \in [-128, 127]$，输出 `o_s8 = 68`（`0x44`） | $188 > 127$，触发上界饱和，输出 `o_s8 = 127`（`0x7F`） |

## 5. F1-A 写回流式残差融合接口

`npu_fusion_add` 位于 `npu_output_pipeline` 中的 `requant_to_oa_packer` 与 `oa_writer` 之间，实现 Conv2D + `ADD_S8` 的片上写回融合（F1-A），免除中间卷积输出的片外往返写回与二次读取。其工作由 `fuse_active = i_fuse_add_en && !i_run_vector` 控制：

- **旁路模式（`fuse_active == 0`）**：`npu_fusion_add` 提供零周期组合旁路，`o_in_ready`、`o_out_valid`、`o_out_data`、`o_out_mask`、`o_out_is_dw`、`o_out_dw_tag` 直接贯通 `requant_to_oa_packer` 与 `oa_writer`。
- **融合模式（`fuse_active == 1`）**：模块内部由主分块状态机（`ST_WAIT_TILE` -> `ST_COLLECT` -> `ST_COMPUTE` -> `ST_DRAIN` -> `ST_OUT`）与残差 B 预取状态机（`RD_IDLE` -> `RD_REQ` -> `RD_WAIT` -> `RD_DONE`）协同工作：
  1. **几何同步与残差 B 并行预取**：在 `ST_WAIT_TILE` 等待 `oa_writer` 发出当前输出分块的几何参数（`i_tile_ready`、`i_tile_offset`、`i_row_stride`、`i_tile_rows`、`i_tile_beats_per_row`），计算残差基址 `rd_base_addr_q = i_fuse_rhs_base + i_tile_offset` 与连续行合并条件 `rd_coalesce_c`。随后 `st_rd_q` 立即通过 `npu_top` 在 `!run_vector` 时复用的 `dw_rd` 线性 DMA 通道发起预取（自动携带 `rd_bypass_guard`，当地址高 4 位为 `0xF` 时识别片上共享暂存区（`0xF000_0000`）并绕过外部访存守卫），将最多 32 拍 64 位残差数据（16 行 × 16 字节）写入 `buf_b_lo/hi[0:31]`，与 Conv2D 计算及量化并行重叠。
  2. **卷积输出收集与下块拉取暂停**：在 `ST_COLLECT` 接收 `requant_to_oa_packer` 送来的 64 位卷积量化结果 A，存入 `buf_a_lo/hi[0:31]` 与 `buf_mask[0:31]`。当 `vec_requant` 发射当前分块最后一拍 Fetch 时（`i_tile_fetch_last = fetch_req && fetch_grant && !fetch_is_dw && fetch_tile_done`），`npu_fusion_add` 置高 `o_fuse_hold_fetch`，在 `npu_output_pipeline` 中门控 `vec_requant.i_fetch_avail`，阻止其提前拉取下一分块 T+1。
  3. **复用 `vec_requant` 四路 `i_vec_add_*` 三阶段融合计算**：当 A 收集满（`collect_full`）、B 预取完成（`st_rd_q == RD_DONE`）且 `vec_requant` 流水排空（`!i_rq_pipe_busy`）后，进入 `ST_COMPUTE`。模块以 8 组子批（每组 4 个字节，对应 `p_compute_lanes = 4`）分三阶段时分复用 `vec_requant` 的七级通道，精确对齐 TFLM `ADD_S8` 语义：
     - **阶段 0（`phase_q == 0`）**：输入 `a_byte + i_fuse_in1_zp`，配置 `(i_fuse_in1_mult, i_fuse_s0_shift, offset=0)`，在第 6 拍写回 `i_vec_add_rounded` 至局部累加缓存 `buf_acc[lane][0:7]`。
     - **阶段 1（`phase_q == 1`）**：输入 `b_byte + i_fuse_in2_zp`，配置 `(i_fuse_in2_mult, i_fuse_s1_shift, offset=0)`，在第 6 拍将 `buf_acc` 预读值 `acc_wb_rd_q` 与 `i_vec_add_rounded` 相加后写回 `buf_acc`。
     - **阶段 2（`phase_q == 2`）**：输入 `buf_acc`，配置 `(i_fuse_out_mult, i_fuse_s2_shift, offset=i_fuse_out_zp, min=i_fuse_act_min, max=i_fuse_act_max)`，在第 7 拍将裁剪后的 8 位结果 `i_vec_add_s8` 原地写回 `buf_a_lo/hi`。
  4. **流式写回与释放暂停**：在 `ST_DRAIN` 等待 8 位流水跟踪移位寄存器 `pipe_vld_q` 清零后进入 `ST_OUT`，将融合后的 `buf_a_lo/hi` 与原始 `buf_mask` 按拍送往 `oa_writer`。末拍握手完成后清零 `fuse_hold_fetch_q` 返回 `ST_WAIT_TILE`，放行 `vec_requant` 处理下一分块。

## 6. `oa_writer` 反压逐级冻结机制

当外部 64 位 AXI4 总线写通道拥塞（`WREADY = 0`）或共享写 DMA 仲裁器忙于服务其他写流时，写回通路自右向左触发五级反压冻结链，在不丢失任何在途数据拍且不引入跨模块组合环路的前提下暂停上游计算发射。主动窄 Fetch、下游反压冻结与 F1-A 分块暂停的逐拍波形如下所示：

![ps_result_ring_bridge 主动窄 Fetch、下游反压冻结与 F1-A 分块暂停时序](figures/timing_ps_bridge_backpressure.png)

1. **第 5 级（外部 AXI4 与共享写 DMA）**：外部 AXI4 从设备拉低 `WREADY = 0`，共享写 DMA 仲裁器同步将 `i_oa_dma_src_wready` 置为 `0`，阻塞当前 64 位写突发拍的提交。
2. **第 4 级（`oa_writer.sv` 停顿与 `output_ready = 0`）**：`oa_writer` 在 `S_WRITE` 状态监测到 `dma_src_wready == 0`（或 VCE 4 项写合并缓冲处于排空阻塞 `vce_coal_draining_q == 1`）时立即拉低 `output_ready = 0`，暂停接收来自上游的新 64 位输出拍。
3. **第 3 级（`npu_fusion_add.sv` 与 `requant_to_oa_packer.sv` 缓冲隔离）**：
   - 在 F1-A 旁路模式（`fuse_active == 0`）下，`npu_fusion_add` 将 `o_in_ready = i_out_ready` 零周期透传给 `requant_to_oa_packer`；在 F1-A 融合模式（`fuse_active == 1`）下，`npu_fusion_add` 在非收集状态或 `buf_a` 收集满（`collect_full`）时置低 `o_in_ready = 0`，并同步拉高 `o_fuse_hold_fetch` 门控 `vec_requant.i_fetch_avail`，阻止下一分块 Tile T+1 提前进入量化流水。
   - `requant_to_oa_packer` 内置 1 项输出 Skid 缓冲（`skid_valid_q`），当 `i_out_ready == 0` 时先将当前已打包的 64 位拍吸收至 Skid 寄存器，并以纯本地寄存条件 `o_in_ready = !will_emit || out_can_load` 向上游反馈反压，切断下游 `WREADY` 到量化流水线的组合路径。
4. **第 2 级（`vec_requant.sv` 七级流水同拍冻结）**：当 `requant_to_oa_packer` 的 Skid 缓冲满载并拉低 `i_out_ready = 0` 且 `vec_requant` 出口 `o_out_valid == 1` 时，`pipe_advance = !o_out_valid || i_out_ready` 立即变为 `0`。该信号同拍关闭全部 4 个 `requant_compute_lane` 的流水使能 `lane_en` 与共享边带移位链（`ser_offset_pipe_q`、`ser_min_pipe_q`、`ser_max_pipe_q`、`pipe_mask`、`dw_tag`），使七级流水原地冻结。同拍已在途的 1 拍 Shared PS SRAM 同步读响应由入口 1 项 Skid 寄存器 `skid_*_q` 无损承接（`skid_valid_q <= 1'b1`），`o_fetch_req` 受 `!skid_valid_q && pipe_advance` 门控立即停止发射新拉取请求。
5. **第 1 级（`ps_result_ring_bridge.sv` 向上游双引擎反压）**：在 `vec_requant` 停止发出 `o_fetch_req` 后，桥接器内待消费数据持续累积：矩阵路径下，Shared PS SRAM 环形区空闲行数 `free_rows_q` 低于下一组需求（或 WS 原地覆写 8 项 RLE 段队列满、IS 4 槽位满）时拉低 `o_group_ready = 0`，门控 `ps_frame_store` 暂停矩阵引擎发射新分组；VCE `DW_CONV_2D` / 4 通道 AvgPool 路径下，2 项寄存器直通队列写满（`dw_cnt_q == 2`）时拉低 `o_dw_ready = 0`，暂停向量引擎继续提交量化请求。下游 `WREADY` 恢复为 `1` 后，冻结链按相反方向逐级释放，所有在途数据从精确停顿拍连续恢复传输。

## 7. 逐通道参数装载与存储组织

逐张量模式在 `init_cfg` 寄存参数后直接由 `requant_pkg` 预处理并广播；逐通道模式由 `vec_requant` 的 `IDLE`/`LOAD`/`COMPUTE` 状态机按需通过 `quant` DMA 通道分段读取 32 位乘数与移位量，并在写入本地存储前实时转换为处理后乘数与移位量：

- **WS 模式与 DW 模式**：共用紧凑的 16 项寄存器阵列 `ws_mul_q[VLEN]` 与 `ws_amt_q[VLEN]`；DW 队列的第二个槽位另设 `dw_mul_slot1_q[VLEN]` 与 `dw_amt_slot1_q[VLEN]`，支持两项 DW 事务流水切换。
- **IS 模式**：实例化 `p_compute_lanes` 组同步读 `regfile` bank（`u_is_mul`、`u_is_amt`，单 bank 深度 `ceil(VLEN * MAX_IA_REUSE / p_compute_lanes)`），按 `row_offset_in_group` 与 `fetch_batch_q` 并发读出 `p_compute_lanes` 路参数，与 Shared PS SRAM 1 拍同步读延迟严格对齐。

RTL 使用有符号运算、显式位宽、参数化数组和同步读写描述硬件，综合工具按目标器件和工艺库映射算术与存储结构。

## 8. 文件依赖与验证入口

`scripts/rtl/source_files.py` 为本地测试补齐工程模块依赖，并将 package 排在使用它的模块之前。ASIC、仿真和 Vivado 的生产入口同时维护明确的源文件清单。`verif/shared/cases/rtl_layout/check.py` 检查每个设计文件中的定义数量、模块与文件名、重复定义、资源选择标志、NPU 文件长度及生产文件依赖。

```bash
python3 verif/shared/cases/rtl_layout/check.py --out build/rtl_layout
python3 verif/arithmetic/cases/requant_compute_lane/run.py --out build/requant_lane --verilator verilator
python3 verif/arithmetic/cases/requant_time_share/run.py --out build/requant_time_share --verilator verilator --vlen 16 --lanes 4 --reuse 32 --bus 64
python3 verif/vector/cases/vector_shared_quant/run.py --out build/vector_shared_quant --verilator verilator
python3 verif/asic/integration/run.py --out build/asic_integration --verilator verilator --jobs 1
python3 verif/fpga/cases/fpga_integration/run.py --out build/fpga_integration --verilator verilator --jobs 1
```

单通道测试使用独立的整数参考结果检查乘法极值、移位范围、向最近偶数舍入、输出裁剪、暂停、复位和清空。集成检查覆盖 WS/IS、逐张量/逐通道、INT8/INT16、尾部通道、DMA 反压、主动窄 Fetch、F1-A 写回残差融合及共享存储水位线控制。综合面积与时序测量使用保存的源码副本及对应文件摘要。
