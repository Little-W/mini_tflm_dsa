# 完整 SoC 与 ASIC NPU 实现说明

## 目标与配置

FPGA 综合顶层为 `soc_top`，板级顶层为 `fpga_top`，目标器件为 Artix-7 `xc7a200tfbg484-3`。布局前 LUT 预算目标为 **50,000**，寄存器间组合逻辑深度控制在 10 级以内，关键路径按少于 7 级收敛。Artix-7 器件布局布线已完成 **120 MHz** 时序收敛（提交 `03a6f1a4` 与 `bf40ed1d`），后续针对 120 MHz 布局后出现的五级布线拥塞完成了四组面积与控制集瘦身优化，并合入 Phase 1 端到端性能改进（合并提交 `c0be6347`）；远期频率目标维持 **150 MHz**（周期约束 **6.666667 ns**）。ASIC 生产顶层为 `npu_top`，总单元面积目标为 **3,500,000**。

历史综合数据、路径分布与功能检查见 [完整 SoC 检查](fpga_150mhz_optimization.md)，模块与文件组织见 [模块说明](rtl_module_layout.md)，工艺参数见 [ASIC 生产配置](asic_npu_r16_150.md)，统一 64 KiB 共享存储与命令流提取器架构见 [硬件架构](architecture.md) 和 [命令流与离线编译](opt_cmd_stream_compiler.md)。

| 项目 | FPGA 基础配置 | FPGA 统一 64 KiB 配置 | ASIC NPU 生产配置 |
| --- | --- | --- | --- |
| 计算阵列 | 16 × 16 | 16 × 16 | 16 × 16 |
| 向量 PE | 8 | 8 | 16 |
| 总线数据宽度 | 64 位 | 64 位 | 64 位 |
| 内部地址宽度 | 32 位 | 32 位 | 19 位 |
| 共享存储 | 7 × 8,192 字节（56 KiB） | 8 × 8,192 字节（64 KiB 三路共享） | 7 × 8,192 字节（或 8 × 8,192 字节） |
| im2col 缓存 | 4,096 字节，128 字节缓存行 | 4,096 字节，128 字节缓存行 | 4,096 字节，128 字节缓存行 |
| PS 帧数与 RAW 空间 | 16 帧，49,152 字节 | 动态三路分区（最高 64 KiB 共享池） | 16 帧，49,152 字节 |
| 量化计算通道 | 2 | 2 | 2 |
| 量化输入缓冲 | 513 位 × 256 行 | 513 位 × 256 行 | 513 位 × 256 行 |
| 控制面命令流 | AXI-Lite 逐条配置 | Plan C `npu_cmd_fetcher`（64 位突发与预取 FIFO） | `npu_axil_top` 集成范围 |
| CPU 与 CPU RAM | PicoRV32，256 KiB RAM | PicoRV32，256 KiB RAM | NPU 综合范围之外 |

生产设计保留 WS、IS、INT8、INT16、逐张量与逐通道量化，以及 im2col、深度卷积、池化、Add 和 Softmax，并在 `npu_top.sv`、`npu_axil_top.sv` 与 `axil_top_with_ram.sv` 中保持 `ENABLE_VECTOR_S16_SPATIAL=1'b1`。容量检查分别统计逻辑数据、参数和状态容量，以及 ASIC 宏的物理容量和 FPGA 器件资源。

## 120 MHz Artix-7 布局布线时序收敛补丁

提交 `03a6f1a4` 与 `bf40ed1d` 在遵守 ASIC 优先原则、不引入 FPGA 原语或厂商综合属性、且保持 `ws_systolic_array.sv` 原貌的前提下，针对 Artix-7 120 MHz 布局布线阶段暴露的六类关键路径完成了寄存切分与预计算收敛：

| 优化项 | 所属模块与文件 | 关键改动 | 周期影响与收敛效果 |
| --- | --- | --- | --- |
| P0 | `vector_subsystem`（`rtl/npu/vector/vector_subsystem.sv`） | 逐拍寄存 `add_burst_eligible_q`，以寄存后的资格标志驱动突发路径与常规引擎的启动门控 | 0 额外周期；切断 `lhs_base_int_reg -> addb_eligible -> start` 的 20 级启动级联 |
| P1-C2 | `ps_result_ring_bridge`（`rtl/npu/writeback/ps_result_ring_bridge.sv`） | 预寄存当前 IS 读槽位基址（拆分为 `is_rd_base_lo_q`、`is_rd_base_hi_q`、`is_rd_base_hi_p1_q`）与末行号 `is_rd_last_row_q`，读地址仅执行低 4 位加法与高位二选一 | 0 额外周期；切断 `is_rd_slot_q -> 12 位进位链 -> BRAM 使能与地址` 组合深度 |
| P1-C3 | `vec_requant`（`rtl/npu/writeback/requant/vec_requant.sv`） | 以两级全寄存输入缓冲（`in_buf_*_q` 与 `skid_*_q`）替代带组合旁路的单槽缓冲，送入七级量化流水线的数据全部由本地寄存头槽 `in_buf_*_q` 驱动 | 切断 BRAM 读出端口 `DOADO` 直通 `u_product` 乘法器入口的跨模块组合路径 |
| P2-C5/C6 | `npu_matrix_engine`（`rtl/npu/top/npu_matrix_engine.sv`） | 寄存偏置基址非零标志 `bias_base_nonzero` 与 `controller_bias_base_nonzero`，并在 `frame_command_start` 拍预锁存 `frame_exec_bias_addr_q` 与 `frame_exec_bias_zero_q` | 0 额外周期；消除 32 位归约高扇出网络，切断 32 位偏置地址进位链至 `exec_bias_present` 与 BRAM 地址的 14 级路径 |
| P2-S16 | `vector_subsystem`（`rtl/npu/vector/vector_subsystem.sv`） | 在 `g_s16_spatial` 的 64 位偏置加法器出口插入单级 valid/ready 流水寄存器（`s16_qreq_valid_q`、`s16_qreq_tag_q`、`s16_qreq_acc_q`、`s16_qreq_mul_q`、`s16_qreq_shift_q`、`s16_qreq_min_q`、`s16_qreq_max_q`） | 保持 `ENABLE_VECTOR_S16_SPATIAL=1'b1`，切断 21 级 `wide_error_s1_q` 跨模块关键路径 |
| P3-WS/IS | `ps_result_ring_bridge`（`rtl/npu/writeback/ps_result_ring_bridge.sv`，提交 `bf40ed1d`） | 预寄存 `ws_inplace_addr_q` 并将 IS 行比较逻辑并行化 | 0 额外周期；收敛 Vivado 120 MHz 剩余的 `-0.221 ns` 建立时间违例路径 |

## Vivado 2024.2.1 拥塞定位与控制集瘦身治理

### Artix-7 120 MHz 拥塞现象与机理定位

在 Vivado 2024.2.1 环境下对 Artix-7 `xc7a200tfbg484-3` 执行 `place_design -directive Explore` 与 `route_design -directive Explore` 的 120 MHz 板级实现时，布局后报告（`fpga_top_a7_utilization_placed.rpt`）与实现日志（`runme.log`）暴露出严重的局部水平布线拥塞：

- 方向性拥塞热点：全局拥塞（Global Congestion）在东向（East）达到 **32×32（五级拥塞，Level 5）**，在西向（West）达到 **16×16（四级拥塞）**，北向（North）与南向（South）均为 8×8；短线拥塞（Short Congestion）在东向达到 16×16，在西向为 4×4。在布线阶段，拥塞触发了 `WARNING: [Route 35-447]`，导致布线器被迫放弃时序优化，转而优先消除重叠节点（`Global Iteration 1` 初期重叠节点数达到 63,259 个，中间建立时间最差负裕量 `WNS` 恶化至 `-1.350 ns`）。
- 布局后资源剖面：全片占用 **67,721 个 Slice LUT**（占器件可用资源的 50.61%，其中逻辑 LUT 为 66,089 个，存储 LUT 为 1,632 个），其中 **LUT6 高达 24,994 个**，伴随 958 个 `MUXF7` 与 147 个 `MUXF8`；触发器总数为 **46,386 个**（17.33%），细分为 24,057 个同步复位 `FDRE`、**21,837 个异步复位 `FDCE`**、365 个异步置位 `FDPE` 与 127 个同步置位 `FDSE`；Block RAM 占用 139 个瓦片（126 个 `RAMB36E1` 与 26 个 `RAMB18E1`），DSP 占用 296 个 `DSP48E1`。
- 唯一控制集膨胀：设计产生了 **1,168 组唯一控制集**（占 Slice 总数的 3.49%）。由于 Artix-7 的单个 Slice 仅允许容纳一组共享时钟、时钟使能（CE）与复位/置位信号的控制集，大量数据通路寄存器挂接了非必要的异步复位（`FDCE` / `FDPE`）与高扇出反压使能信号（例如 `m_axi_wready` 直驱写缓冲 CE），与同步复位寄存器（`FDRE`）混布后降低了 Slice 内的触发器打包密度，迫使 `Explore` 布局策略将宽位宽多路选择锥过度集中于芯片东侧与中部，最终耗尽水平布线通道。

![Artix-7 120 MHz 布线拥塞定位与控制集瘦身治理架构](figures/vivado_congestion_controlset_opt.png)

### 四大 RTL 面积与控制集瘦身举措

针对上述 LUT6 宽多路选择锥、高扇出反压信号与异步复位控制集膨胀问题，项目在不改变对外协议和 0-LSB 数值精度的前提下，依次合入了四组 RTL 瘦身改动：

| 举措批次与提交 | 覆盖模块 | 关键重构机理 | 实测资源与逻辑深度变化 |
| --- | --- | --- | --- |
| `area-opt-1`（`c70e4e3f`） | `axi_dual_block_dma`、`axi_linear_block_dma`、`ps_result_ring_bridge`、`ia_ps_channel_ram` | 将 `dma_register_buffer` 重构为环形 2 槽写缓冲（输入直连 D 端且仅由上游驱动 CE），切断 `m_axi_wready` 至 CE 的高扇出与上游逻辑锥吸收；以 4×8 移位加法替代 `RD_ISSUE_MERGE_LO` 乘法器，并以 64 位融合字节旋转器替代 128 位写移位与拼接选择；将 `ps_result_ring_bridge` 的 `wr_bank_rot` 折叠为 4:1 选择、提纯 `is_bank_word`、精简 8 通道输出选择并展平 `is_free_slots_eff_n`；将 `ia_ps_channel_ram` 的 `o_sp_rd_data` 拆分为两级 MUX | `axi_linear_block_dma` DSP 从 **1 降至 0**；`ps_result_ring_bridge` LUT6 从 **1,207 降至 815**，MUXF 从 28 降至 14，最大逻辑级数从 11 级降至 8 级 |
| `area-opt-2`（`c1a7397f`） | `vec_requant`（含 `requant_compute_lane` 与 `requant_shared_multiplier`）、`ia_loader_ctrl`、`kernel_loader_ctrl`、`vector_subsystem`、`npu_axil_reg_if` | 精简量化模块、数据加载控制器、突发加法子系统与 AXI-Lite 寄存器接口的宽多路选择逻辑，并去除数据通路寄存器上的冗余异步复位与重复使能控制集 | 5 组模块合计净减 **1,513 个 LUT**、**530 个 LUT6**、**1,152 个 FF**、**4,583 个 FDCE/PE** 与 **2 个 DSP** |
| `area-vec-ctrl-slim`（`1bcdedd8`） | `vector_control`、`vector_operand_store`、`npu_task_configuration` 等 4 个相关模块 | 重构向量控制状态译码、操作数存储选通与任务配置寄存器群，压缩宽多路复用树并剥离数据寄存器的异步复位 | 4 个模块合计净减 **579 个 LUT**、**2,468 个 FDCE**、**2 个 DSP** 与 **175 个 MUXF**；各模块最长组合逻辑级数均收敛至 **≤ 12 级** |
| `phase1-a-im2col-v2`（`ac0ffddb`） | `conv_im2col_frontend`（配合 `npu_top`、`axi_dual_block_dma`、`axi_block_dma_arbiter`） | 在引入零气泡调度、128 位本地 SRAM 直通读通道与 `C=1/3` 卷积核 `kx` 打包优化的同时，剥离坐标与数据流水寄存器上的非必要异步复位，仅保留状态机与握手有效位的复位 | `conv_im2col_frontend` 的 **FDCE 从 3,137 降至 65（降幅 98.5%）** |

### 拥塞感知 Vivado 实现策略与 RTL 存储属性规范

为配合 RTL 层的控制集与面积瘦身，项目同步更新了综合与实现 Tcl 脚本以及 RTL 编码约束：

1. 拥塞感知实现指令（提交 `c1a7397f`）：在 `scripts/fpga/vivado_implement_mapped_soc.tcl` 与 `scripts/fpga/vivado_synth_soc.tcl` 中，将默认实现指令流切换为 `opt_design -directive ExploreArea`、`place_design -directive AltSpreadLogic_high`、`phys_opt_design -directive AggressiveExplore` 与 `route_design -directive AlternateCLBRouting`（各阶段指令均支持通过 `VIVADO_OPT_DIRECTIVE`、`VIVADO_PLACE_DIRECTIVE`、`VIVADO_PHYS_OPT_DIRECTIVE` 与 `VIVADO_ROUTE_DIRECTIVE` 环境变量覆盖）。`vivado_implement_mapped_soc.tcl` 在布局后与布线后分别追加 `report_design_analysis -congestion -complexity` 与 `report_design_analysis -congestion`，用于定量跟踪拥塞等级。在工程批处理脚本 `fpga/vivado/tflm_ai_dsa_soc/scripts/run_batch_impl.tcl` 中，默认实现策略由 `Performance_Explore` 切换为 `Congestion_SpreadLogic_high`。
2. 禁止业务 RTL 强制指定存储属性（提交 `f36d77f7`）：提交 `f36d77f7` 移除了 `rtl/npu/buffers/ia_ps_channel_ram.sv` 中的 `.p_ram_style("block")` 覆盖参数以及 `rtl/axi_top/npu_cmd_fetcher.sv` 中的 `(* ram_style = "distributed" *)` 属性。为兼顾 ASIC 综合移植性与 FPGA 工具自动推断能力，项目严格禁止在业务 RTL 中强制指定 `ram_style`、`p_ram_style` 或 `rom_style`，存储结构统一由标准可综合同步/异步读写模板交由综合工具推断。

## Plan C 硬件命令流与统一 64 KiB 三路共享 SRAM 现状

### Plan C 硬件命令流提取器（`npu_cmd_fetcher`）

提交 `f7699cf4` 在 `rtl/axi_top/npu_axil_top.sv` 中集成了独立硬件命令流提取器 `rtl/axi_top/npu_cmd_fetcher.sv`，提交 `1cb55f07` 进一步在其中加入了 64×64 位命令预取 FIFO（不含强制 `ram_style` 属性，由 `f36d77f7` 清理）。该模块与 `npu_top` 分时共享同一条 64 位 AXI4 只读通道，仅在计算主体空闲、无在途总线事务且无待处理启动脉冲时接管读通道，按 64 位描述符突发拉取配置流，并直接写入 `npu_axil_reg_if` 的内部寄存器写端口：

- 初始无预取版本在 ASIC 逻辑综合下的面积增量为 **+1.22 kGE**，触发器总量为 **74 个**。
- 在 Xilinx Artix-7 器件综合与布局布线评估下，组合逻辑深度为 **10 级**，满足 120 MHz 时钟约束且不引入新的关键路径。

### 统一 64 KiB 三路共享 SRAM 与 im2col 直通通道

提交 `4b4a3104` 在 `rtl/npu/buffers/ia_ps_channel_ram.sv`、`rtl/npu/buffers/ia_ps_shared_ram.sv` 与 `rtl/axi_top/npu_local_sram_router.sv` 中将片上共享存储统一为单一 64 KiB 物理池，取消独立物理暂存区阵列，并支持逐层动态存储体分区；提交 `ac0ffddb` 进一步在 `rtl/npu/top/npu_top.sv` 中接入了 `conv_im2col_frontend` 的 128 位本地 SRAM 直通读通道（外部路由端口享有严格优先权，未命中或外部占用时自动退让）：

- 物理容量与映射：由 8 个容量为 8 KiB 的 128 位宽、512 行同步单读单写物理存储体构成，支持 16 位逐字节写掩码。在 Xilinx 7 系列 FPGA 上，每个 8 KiB 存储体映射为 2 块 `RAMB36E1` 的完整数据位（8 个存储体合计 **16 块 `RAMB36E1`**，奇偶校验位不计入软件可见容量）；在 ASIC 配置下，由 `smic40_sram_1r1w` 实例化 **32 个 `RAMTP128X16`** 宏单元实现。
- 动态分区机制：软件或离线编译器通过 `REG_SHARED_SCRATCH_BANKS`（偏移 `0x118`）在输入激活（IA）缓存、部分和（PS）缓存与片上共享暂存区（Scratchpad）三者之间按层划拨物理存储体。复位默认分配 6 个存储体（48 KiB）给片上暂存区，保留 1 个存储体（8 KiB）给 IA 与 1 个存储体（8 KiB）给 PS；将该寄存器写为 0 时关闭片上地址拦截，全部 64 KiB 归 IA 与 PS 共用。
- 时序收敛结构：`ia_ps_shared_ram.sv` 对 PS 读返回路径采用寄存器化两级 4:1 选择结构（每比特 2 级 LUT6），对 IA 读返回路径采用单级 4:1 选择结构（每比特 1 级 LUT6）；`ia_ps_channel_ram.sv` 对 `o_sp_rd_data` 采用两级存储体与分块多路选择结构；`npu_local_sram_router.sv` 对未命中片上拦截区间的访问提供零气泡外部直通，避免宽存储多路选择恶化 120 MHz 时序。

## RTL 与量化组织

每个模块或 package 使用独立源文件。NPU 文件长度以少于 1,500 行为维护目标，同一字段的流水状态使用阶段数组。算术、比较、选择、移位及通用存储由标准可综合 RTL 描述，资源由综合工具自动推断，严禁在业务 RTL 中强制添加 `ram_style`、`p_ram_style` 或 `rom_style` 属性，说明性注释使用中文。

`vec_requant` 管理配置、参数访问、WS/IS 顺序、两级全寄存输入缓冲（`in_buf_*_q` 与 `skid_*_q`）和输出组装，`requant_compute_lane` 实现 INT8/INT16 的单通道量化。逐张量参数广播到通道入口，逐通道参数按元素读取。七级算术流水线由通用乘法、移位、舍入和裁剪组成。FPGA 的两个计算通道每八个发射周期处理一行，256 行输入缓冲保存阵列结果。

向量深度卷积在 `SHARED_QUANT_ENABLE` 配置下通过量化请求接口共享 `vec_requant`；本地向量配置通过共用标量乘法与舍入单元完成相应运算。Add、平均池化和 Softmax 复用本地标量算术；提交 `dffeb204`（`phase1-b-vecpool`）折叠了 `DW_FINISH` 收尾周期、流水化了空间与全局池化通路，并新增了不占用 DSP 与 BRAM 的 4 通道倒数乘法平均池化。`vector_add_s8_burst` 采用 64 字节（8 拍）双子批次交错突发架构，将 Artix-7 组合深度控制在 13 级以内。各配置的数值与周期行为独立检查，具体接口见 [量化说明](unified_requant.md)。

## 同步存储

公共 `regfile` 使用同步读取、按组写入掩码和读使能保持。需要 SRAM 的 ASIC 配置经 `smic40_sram_1r1w` 映射至工艺库宏。状态与有效标志决定数据可用性，数据阵列采用适合目标存储的读写模板。

生产配置的 `IA_COMPACT_ENABLE=0`，量化输入缓冲为 513 × 256 = **131,328 位**。ASIC 使用 **33 个 `RAMTP1024X16`**，物理容量为 **540,672 位**。每行最后一个宽度切片仅使用一位，其他位的写掩码关闭。同步读取暂停时保存宏输出及读取选择状态。

在 7 × 8 KiB 基础生产配置下，完整 ASIC 结构包含 **60 个 `RAMTP128X16`** 和 **105 个 `RAMTP1024X16`**，合计 **165 个 SRAM 宏**；切换至 8 × 8 KiB 统一 64 KiB 共享存储配置时，共享数据存储体对应 **32 个 `RAMTP128X16`** 宏单元。结构检查保留 256 个阵列计算单元与 16 个向量 PE。实际单元面积和时序由 DC 读取标准单元库及 SRAM 库后生成。

## 功能与结构检查

完整 FPGA 与 ASIC 功能检查覆盖矩阵运算、容量边界、输出模式、紧凑输入格式、统一 64 KiB 三路动态分区、源与目的地址安全重叠以及 Plan C 硬件命令流执行，并检查帧地址、FIFO、DMA、复位和错误恢复。在合并提交 `c0be6347` 下，三模型端到端 Verilator 仿真全部以 0-LSB 误差通过：MNIST CNN 实测 18,741 周期（0.156 ms @ 120 MHz，加速 1,229.02×，3/3 样本通过），ResNet-8 CIFAR-10 实测 166,166 周期（1.385 ms @ 120 MHz，加速 3,495.44×，`final_hash=0x700b354c`），MobileNetV1 VWW 实测 313,354 周期（2.611 ms @ 120 MHz，加速 1,518.93×，`final_hash=0x7e436801`）。详细对比见 [仿真与 FPGA 验证说明](verification.md)。

ASIC 功能仿真使用同步读、逐位写掩码和同址并发检查模型。DC 输入准备使用真实生产参数、源文件清单及约束副本；结构检查核对宏连接与计算规模。工艺映射状态与功能仿真状态分别记录。

## 运行命令

```bash
python3 verif/shared/cases/rtl_layout/check.py --out build/rtl_layout
python3 verif/fpga/cases/fpga_integration/run.py --out build/fpga_integration --verilator verilator --jobs 1
python3 verif/asic/integration/run.py --out build/asic_integration --verilator verilator --jobs 1
python3 verif/arithmetic/cases/requant_group_buffer_npu/run.py --source-root . --out build/asic_structure
python3 scripts/fpga/open_fpga_synth.py --source-root . --cases soc_top \
  --out build/soc_measurement --max-register-path-cells 10 --require-register-path-limit
python3 scripts/asic/run_ps_synthesis.py --profile npu_r16_150 \
  --prepare-only --out build/asic/npu_r16_150_prepare
```

拥塞感知映射网表与板级批处理布局布线入口如下：

```bash
vivado -mode batch -source scripts/fpga/vivado_implement_mapped_soc.tcl \
  -tclargs build/soc_measurement/mapped.v soc_measurement.xdc build/vivado_soc_impl
vivado -mode batch -source fpga/vivado/tflm_ai_dsa_soc/scripts/run_batch_impl.tcl \
  -tclargs build/vivado/tflm_ai_dsa_soc_impl xc7a200tfbg484-3 16 4
```

DC 生产入口默认请求 5,000 个不同建立时间端点和 5,000 个不同保持时间端点，同时导出完整路径、分层面积、设计检查及 SRAM 时钟弧检查。完整运行参数见 [ASIC 综合配置](asic_npu_r16_150.md)。
