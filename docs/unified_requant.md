# 统一量化运算与写回流水线架构

## 1. 输出流水线结构与模块组织

`npu_output_pipeline` 将矩阵计算结果、深度可分离卷积结果以及写回残差融合统一组织为五级协同通路：`ps_result_ring_bridge`（Shared PS SRAM 统一结果池与 DW 直通队列）-> `vec_requant`（主动窄 Fetch 七级量化流水线）-> `requant_to_oa_packer`（无 BRAM 单拍打包与 Skid 缓冲）-> `npu_fusion_add`（F1-A 写回流式残差融合，未启用时零周期旁路）-> `oa_writer`（GEMM 与 VCE 2D 统一写回控制）。

```mermaid
flowchart LR
    G["GEMM 最终累加行"] --> B["ps_result_ring_bridge\nShared PS SRAM 环形区 + IS 转置"]
    D["VCE DW 累加结果"] --> B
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
| `rtl/npu/writeback/bridge/ps_result_ring_bridge.sv` | Shared PS SRAM 环形结果池、并发水位线、IS 4-bank 循环转置、WS 原地覆写 RLE 段队列与 DW 两项直通队列 |
| `rtl/npu/writeback/requant/vec_requant.sv` | 参数装载、主动窄 Fetch 调度、两级输入寄存、共享边界移位链、多客户端通道复用与窄流输出 |
| `rtl/npu/writeback/requant/requant_compute_lane.sv` | 单通道 INT8/INT16/NMSIS 宽模式量化运算、有效位控制与 Lane 0 标量旁路 |
| `rtl/npu/writeback/requant/requant_shared_multiplier.sv` | 共享四路 16 位部分积乘法器（3:2 CSA 与 48 位原生加法器），支持 32×32 与 NMSIS 48×16 |
| `rtl/npu/writeback/requant/requant_shift_pipeline.sv` | 粗（32/16/8 位）与细（4/2/1 位）两级算术右移、最近偶数舍入及可选 Lane 0 八位随机舍入 |
| `rtl/npu/writeback/packer/requant_to_oa_packer.sv` | 无 BRAM 实时打包/拆分与 1 项输出 Skid 缓冲，切断写回组合反压链 |
| `rtl/npu/writeback/fusion/npu_fusion_add.sv` | F1-A Conv2D + `ADD_S8` 写回流式残差融合模块（未启用时零周期组合旁路） |
| `rtl/npu/writeback/writer/oa_writer.sv` | GEMM 与 VCE 2D 统一 DMA 写回控制，并向 `npu_fusion_add` 提供分块几何信息 |
| `rtl/npu/writeback/requant_pkg.sv` | 参数预处理函数（`requant_prepare_multiplier`、`requant_prepare_amount`）与公共流水延迟常量 |
| `rtl/npu/writeback/writeback_helpers.sv` | 写回比较器、分组行差值、末块/末组判定与舍入加法等辅助子模块 |

## 2. `ps_result_ring_bridge` 桥接机制

`ps_result_ring_bridge` 承担上游矩阵累加器、VCE `DW_CONV_2D` 与下游 `vec_requant` 之间的数据池化、转置和速率解耦：

1. **GEMM 写入与共享 SRAM 仲裁**：GEMM 最终累加行（`i_gemm_valid`、`i_gemm_tile_done`、`i_gemm_data[p_size]`）写入 4-bank × 128-bit 1R1W Shared PS SRAM 的顶部环形区（`i_ring_base_addr`，默认深度 `p_ring_rows = 64` 行）。上游 `ps_buffer` 与 `vector_shared_store` 拥有更高的端口优先级，桥接器通过 `i_ram_wr_busy` 与 `i_ram_rd_busy` 让出访问，并将晚到的 `i_ram_rd_busy` 后置到 `o_fetch_grant` 与 `o_ram_rd_en` 的末级选择。
2. **WS 线性模式与原地覆写 RLE 段队列**：WS 模式按行写入环形区；当上游启用原地覆写（`i_gemm_inplace_valid`、`i_gemm_inplace_addr`）时，桥接器使用 8 项行程编码（RLE）段队列（`seg_base_q`、`seg_start_ptr_q`、`seg_end_ptr_q`）记录连续物理地址段，取代 64×12 位逐行地址表。水位线 `free_rows_q`、`ws_non_empty_q`、`ws_rd_inplace_q`、`ws_seg_ready_q` 及 `inplace_busy_q` 均在同拍预计算并寄存，为上游提供 `o_group_ready` 与 `o_inplace_busy`。
3. **IS 4-bank 循环转置模式**：IS 模式写入时按行号低两位对四个 128 位 bank 循环交错（`wr_chunks[2'(b) - is_wr_row_q[1:0]]`），整块写满后置位 `is_slot_ready_q`。读出时四 bank 并发使能（`4'b1111`），单拍无冲突读出转置后的 4 路列元素，当前读槽位的基址（拆分为低 4 位、高位与高位加一）及末行号均预寄存以缩短地址到 BRAM 使能路径。
4. **VCE `DW_CONV_2D` 两项直通队列与参数直装**：DW 结果不写入 Shared PS SRAM，而是进入桥接器内部独立的两项寄存器队列（`dw_q_acc_q[2][p_size]` 及 `tag/mask/offset/min/max/count`），消除与 `vector_shared_store` 的端口争用。接收 DW 请求时，`o_dw_param_we` 与 `o_dw_param_wr_slot` 将该槽位的逐通道 `(mul, right)` 参数直接装入 `vec_requant` 双槽参数缓存（槽 0 复用 `ws_mul_q`/`ws_amt_q`，槽 1 使用 `dw_mul_slot1_q`/`dw_amt_slot1_q`）；同时桥接器维护 `dw_tag_addr_q[2]` 与 `dw_tag_cnt_q[2]`，供 `oa_writer` 按 1 位 `i_dw_lookup_tag` 组合查表获取目标写回地址与有效列数。
5. **主动窄 Fetch 握手协议**：桥接器通过 `o_fetch_avail`、`o_fetch_is_dw`、`o_fetch_dw_count` 指示可读数据；`vec_requant` 给出 `o_fetch_req`、`o_fetch_row_sel[3:0]`、`o_fetch_batch_sel[1:0]`、`o_fetch_row_done` 与 `o_fetch_tile_done`。握手成功（`o_fetch_grant`）后的下一周期，桥接器输出与同步 SRAM 1 拍读延迟对齐的 `o_fetch_rsp_valid`、`o_fetch_rsp_data[p_compute_lanes]`、`o_fetch_rsp_is_dw` 及 VCE 边带元数据（`o_dw_meta_*`）。WS 与 DW 在每行末拍推进读指针，IS 模式在整块末拍释放分块槽位。

## 3. `vec_requant` 120 MHz 两级输入寄存与时序设计

为满足 Artix-7 120 MHz 时序收敛，`vec_requant` 在共享 SRAM 读响应与七级量化乘法器之间建立了明确的两级输入寄存边界，并配合控制路径预归约切断长组合链：

1. **第一级：响应对齐参数与元数据寄存（`i_fetch_grant` 边沿）**：在 `o_fetch_req && i_fetch_grant` 边沿，`vec_requant` 采样并寄存 `rsp_gemm_mask_q`、`rsp_row_last_q`、`rsp_s16_q`、`rsp_use_is_bank_q` 以及 WS/DW/逐张量参数 `rsp_ws_mul_q`、`rsp_ws_amt_q`；IS 逐通道模式同时触发 `p_compute_lanes` 个同步读 `regfile` 参数 bank（`u_is_mul`、`u_is_amt`，`p_sync_read=1'b1`）。下一周期 `i_fetch_rsp_valid` 到达时，数据与对应通道的乘数、移位量、掩码、零点及激活上下限已在同拍就绪。
2. **第二级：两项全寄存输入缓冲（`in_buf_*_q` 与 `skid_*_q`）**：所有到达的响应拍（`i_fetch_rsp_data`、`rsp_mul_eff`、`rsp_amt_eff`、`rsp_mask_eff`、`rsp_offset_eff`、`rsp_min_eff`、`rsp_max_eff` 及行末/格式/DW 标签）均先写入两项全寄存输入缓冲，不经过任何从 BRAM 读口（`DOADO`）直连乘法器 `u_product` 的组合旁路：
   - 正常推进（`in_buf_take = !in_buf_valid_q || pipe_advance`）时，若 `skid_valid_q` 有效则由 `skid_*_q` 补位至 `in_buf_*_q`（若同拍有新响应到达则存入 `skid_*_q`），否则直接将新响应写入 `in_buf_*_q`。
   - 下游反压（`!in_buf_take`）时，已在途的 1 拍 SRAM 读响应由 `skid_*_q` 无损吸收；同时 `o_fetch_req` 受 `!skid_valid_q && pipe_advance` 门控，立即暂停新请求发射。
   - 送入七级量化通道 `u_lane` 的 `in_beat_*` 全部由本地头槽寄存器 `in_buf_*_q` 直接驱动。
3. **控制与算术路径时序优化**：分块坐标推进条件 `tile_adv_ready_pre`、`tile_col_adv_en_pre` 与次态坐标预先归约，使晚到的 `i_fetch_grant` 仅经过末级单级 LUT 进入 `tile_row`/`tile_col` 时钟使能；组行数差值与容量比较采用拆分借位选择与 3:2 CSA 结构；参数 DMA 剩余字数和基址计算采用 3:2 CSA 与 16+16 位进位选择加法器。出口侧 `requant_to_oa_packer` 再提供 1 项输出 Skid 缓冲，与 `vec_requant` 输入两级寄存共同隔离上下游反压。

## 4. 多客户端复用与七级量化流水线

`vec_requant` 实例化 `p_compute_lanes` 个 `requant_compute_lane`，并配置 `p_delayed_parameters=1'b0` 与 `p_external_bounds=1'b1`（偏移与激活上下限由 `vec_requant` 内部的共享移位链 `ser_offset_pipe_q`、`ser_min_pipe_q`、`ser_max_pipe_q` 统一传递，避免各通道重复寄存）。以下四类客户端在互斥协议下复用同一组量化硬件：

| 客户端 | 复用通道 | 接口与数据路径说明 |
|---|---|---|
| GEMM / Conv2D（WS/IS） | 全部 `p_compute_lanes` 路 | 主动 Fetch 自 `ps_result_ring_bridge`，支持逐张量与逐通道、INT8 与 INT16 |
| VCE `DW_CONV_2D` | 全部 `p_compute_lanes` 路 | 主动 Fetch 自桥接器 DW 两项直通队列，复用 `ws_mul_q/ws_amt_q` 槽 0 与 `dw_mul_slot1_q/dw_amt_slot1_q` 槽 1 |
| 共享 S16 标量宽模式 | 仅 Lane 0（`ENABLE_S16=1`） | 通过 `i_s16_req_*` / `o_s16_rsp_*` 处理 NMSIS 64 位宽累加值、Q15 系数及范围合法性检查 |
| VCE 标量旁路 | 仅 Lane 0 | 通过 `i_vec_scalar_*` 复用 64 位乘积抽头、纯移位模式、8 位随机舍入（`i_vec_scalar_sr_en`）及 3:2 CSA 并行限幅 |
| 并行 `ADD_S8` / `ADD_S16` | 全部 `p_compute_lanes` 路 | 通过 `i_vec_add_*` 输入并返回 `o_vec_add_rounded` 与 `o_out_s8`/`o_out_s16`；在 `npu_output_pipeline` 中按 `i_run_vector` 在 `vector_engine` 与 `npu_fusion_add` 间静态切换 |

`requant_pkg::REQUANT_LATENCY` 为 7，单通道 `requant_compute_lane` 的七个使能边沿分工如下：

| 使能边沿 | 运算与子模块 |
|---|---|
| 1 至 3 | `requant_shared_multiplier` 锁存操作数、计算四路 16 位部分积、经 3:2 CSA 与 48 位加法器形成有符号 64 位乘积（Lane 0 可选宽模式范围检查） |
| 4 至 5 | `requant_shift_pipeline` 执行粗移位（32/16/8 位）与细移位（4/2/1 位），输出 34 位有符号商与最近偶数（或随机舍入）增量 |
| 6 | `requant_round_add` 完成 35 位商、输出零点偏移与舍入增量求和并寄存至 `rounded_q`（同时导出 `o_rounded` 供 `ADD_S8` 阶段 0/1 使用） |
| 7 | 比较 `active_min`/`active_max` 与 INT8/INT16 精度上下限，寄存裁剪结果 `o_s8`/`o_s16`（无效尾部通道及宽模式错误清零） |

流水线每个使能周期可接收一拍数据。`i_en` 为零时数据、有效位和掩码共同冻结；复位或 `i_clear` 清空有效状态。INT16 输出模式固定使用零输出偏移。

## 5. F1-A 写回流式残差融合接口

`npu_fusion_add` 位于 `npu_output_pipeline` 中的 `requant_to_oa_packer` 与 `oa_writer` 之间，实现 Conv2D + `ADD_S8` 的片上写回融合（F1-A），免除中间卷积输出的片外往返写回与二次读取。其工作由 `fuse_active = i_fuse_add_en && !i_run_vector` 控制：

- **旁路模式（`fuse_active == 0`）**：`npu_fusion_add` 提供零周期组合旁路，`o_in_ready`、`o_out_valid`、`o_out_data`、`o_out_mask`、`o_out_is_dw`、`o_out_dw_tag` 直接贯通 `requant_to_oa_packer` 与 `oa_writer`。
- **融合模式（`fuse_active == 1`）**：模块内部由主分块状态机（`ST_WAIT_TILE` -> `ST_COLLECT` -> `ST_COMPUTE` -> `ST_DRAIN` -> `ST_OUT`）与残差 B 预取状态机（`RD_IDLE` -> `RD_REQ` -> `RD_WAIT` -> `RD_DONE`）协同工作：
  1. **几何同步与残差 B 并行预取**：在 `ST_WAIT_TILE` 等待 `oa_writer` 发出当前输出分块的几何参数（`i_tile_ready`、`i_tile_offset`、`i_row_stride`、`i_tile_rows`、`i_tile_beats_per_row`），计算残差基址 `rd_base_addr_q = i_fuse_rhs_base + i_tile_offset` 与连续行合并条件 `rd_coalesce_c`。随后 `st_rd_q` 立即通过 `npu_top` 在 `!run_vector` 时复用的 `dw_rd` 线性 DMA 通道发起预取（自动携带 `rd_bypass_guard`，支持从外部内存或 `0xF000_0000` 片上 Scratchpad 读取），将最多 32 拍 64 位残差数据（16 行 × 16 字节）写入 `buf_b_lo/hi[0:31]`，与 Conv2D 计算及量化并行重叠。
  2. **卷积输出收集与下块拉取暂停**：在 `ST_COLLECT` 接收 `requant_to_oa_packer` 送来的 64 位卷积量化结果 A，存入 `buf_a_lo/hi[0:31]` 与 `buf_mask[0:31]`。当 `vec_requant` 发射当前分块最后一拍 Fetch 时（`i_tile_fetch_last = fetch_req && fetch_grant && !fetch_is_dw && fetch_tile_done`），`npu_fusion_add` 置高 `o_fuse_hold_fetch`，在 `npu_output_pipeline` 中门控 `vec_requant.i_fetch_avail`，阻止其提前拉取下一分块 T+1。
  3. **复用 `vec_requant` 四路 `i_vec_add_*` 三阶段融合计算**：当 A 收集满（`collect_full`）、B 预取完成（`st_rd_q == RD_DONE`）且 `vec_requant` 流水排空（`!i_rq_pipe_busy`）后，进入 `ST_COMPUTE`。模块以 8 组子批（每组 4 个字节，对应 `p_compute_lanes = 4`）分三阶段时分复用 `vec_requant` 的七级通道，精确对齐 TFLM `ADD_S8` 语义：
     - **阶段 0（`phase_q == 0`）**：输入 `a_byte + i_fuse_in1_zp`，配置 `(i_fuse_in1_mult, i_fuse_s0_shift, offset=0)`，在第 6 拍写回 `i_vec_add_rounded` 至局部累加缓存 `buf_acc[lane][0:7]`。
     - **阶段 1（`phase_q == 1`）**：输入 `b_byte + i_fuse_in2_zp`，配置 `(i_fuse_in2_mult, i_fuse_s1_shift, offset=0)`，在第 6 拍将 `buf_acc` 预读值 `acc_wb_rd_q` 与 `i_vec_add_rounded` 相加后写回 `buf_acc`。
     - **阶段 2（`phase_q == 2`）**：输入 `buf_acc`，配置 `(i_fuse_out_mult, i_fuse_s2_shift, offset=i_fuse_out_zp, min=i_fuse_act_min, max=i_fuse_act_max)`，在第 7 拍将裁剪后的 8 位结果 `i_vec_add_s8` 原地写回 `buf_a_lo/hi`。
  4. **流式写回与释放暂停**：在 `ST_DRAIN` 等待 8 位流水跟踪移位寄存器 `pipe_vld_q` 清零后进入 `ST_OUT`，将融合后的 `buf_a_lo/hi` 与原始 `buf_mask` 按拍送往 `oa_writer`。末拍握手完成后清零 `fuse_hold_fetch_q` 返回 `ST_WAIT_TILE`，放行 `vec_requant` 处理下一分块。

## 6. 逐通道参数装载与存储组织

逐张量模式在 `init_cfg` 寄存参数后直接由 `requant_pkg` 预处理并广播；逐通道模式由 `vec_requant` 的 `IDLE`/`LOAD`/`COMPUTE` 状态机按需通过 `quant` DMA 通道分段读取 32 位乘数与移位量，并在写入本地存储前实时转换为处理后乘数与移位量：

- **WS 模式与 DW 模式**：共用紧凑的 16 项寄存器阵列 `ws_mul_q[VLEN]` 与 `ws_amt_q[VLEN]`；DW 队列的第二个槽位另设 `dw_mul_slot1_q[VLEN]` 与 `dw_amt_slot1_q[VLEN]`，支持两项 DW 事务流水切换。
- **IS 模式**：实例化 `p_compute_lanes` 组同步读 `regfile` bank（`u_is_mul`、`u_is_amt`，单 bank 深度 `ceil(VLEN * MAX_IA_REUSE / p_compute_lanes)`），按 `row_offset_in_group` 与 `fetch_batch_q` 并发读出 `p_compute_lanes` 路参数，与 Shared PS SRAM 1 拍同步读延迟严格对齐。

RTL 使用有符号运算、显式位宽、参数化数组和同步读写描述硬件，综合工具按目标器件和工艺库映射算术与存储结构。

## 7. 文件依赖与验证入口

`scripts/rtl/source_files.py` 为本地测试补齐工程模块依赖，并将 package 排在使用它的模块之前。ASIC、仿真和 Vivado 的生产入口同时维护明确的源文件清单。`verif/shared/cases/rtl_layout/check.py` 检查每个设计文件中的定义数量、模块与文件名、重复定义、资源选择标志、NPU 文件长度及生产文件依赖。

```bash
python3 verif/shared/cases/rtl_layout/check.py --out build/rtl_layout
python3 verif/arithmetic/cases/requant_compute_lane/run.py --out build/requant_lane --verilator verilator
python3 verif/arithmetic/cases/requant_time_share/run.py --out build/requant_time_share --verilator verilator --vlen 16 --lanes 4 --reuse 32 --bus 64
python3 verif/vector/cases/vector_shared_quant/run.py --out build/vector_shared_quant --verilator verilator
python3 verif/asic/integration/run.py --out build/asic_integration --verilator verilator --jobs 1
python3 verif/fpga/cases/fpga_integration/run.py --out build/fpga_integration --verilator verilator --jobs 1
```

单通道测试使用独立的整数参考结果检查乘法极值、移位范围、最近偶数舍入、输出裁剪、暂停、复位和清空。集成检查覆盖 WS/IS、逐张量/逐通道、INT8/INT16、尾部通道、DMA 反压、主动窄 Fetch、F1-A 写回残差融合及共享存储水位线控制。综合面积与时序测量使用保存的源码副本及对应文件摘要。
