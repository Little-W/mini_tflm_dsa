# 完整 SoC 与 ASIC NPU 实现说明

## 目标与配置

FPGA 综合顶层为 `soc_top`，板级顶层为 `fpga_top`，器件为 Artix-7 `xc7a200tfbg484-3`。布局前 LUT 预算目标为 **50,000**，寄存器间组合逻辑深度按 10 级以内控制，重点路径按少于 7 级收敛。当前 Artix-7 布局布线已完成 **120 MHz** 时序收敛（对应提交 `03a6f1a4`），远期频率目标仍为 **150 MHz**（周期约束 **6.666667 ns**）。ASIC 生产顶层为 `npu_top`，总单元面积目标为 **3,500,000**。

历史综合基值、路径分布与功能检查见 [完整 SoC 检查](fpga_150mhz_optimization.md)，模块与文件组织见 [模块说明](rtl_module_layout.md)，工艺参数见 [ASIC 生产配置](asic_npu_r16_150.md)，统一 64 KiB 共享存储与命令流提取器架构见 [硬件架构](architecture.md) 和 [命令流与离线编译](opt_cmd_stream_compiler.md)。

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
| 控制面命令流 | AXI-Lite 逐条配置 | Plan C `npu_cmd_fetcher`（64 位突发） | `npu_axil_top` 集成范围 |
| CPU 与 CPU RAM | PicoRV32，256 KiB RAM | PicoRV32，256 KiB RAM | NPU 综合范围之外 |

生产设计保留 WS、IS、INT8、INT16、逐张量与逐通道量化，以及 im2col、深度卷积、池化、Add 和 Softmax，并在 `npu_top.sv`、`npu_axil_top.sv` 与 `axil_top_with_ram.sv` 中保持 `ENABLE_VECTOR_S16_SPATIAL=1'b1`。容量检查分别统计逻辑数据、参数和状态容量，ASIC 宏的物理容量及 FPGA 资源。

## 120 MHz Artix-7 布局布线时序收敛补丁

提交 `03a6f1a4` 在遵守 ASIC 优先原则、不引入 FPGA 原语或厂商综合属性、且保持 `ws_systolic_array.sv` 原貌的前提下，针对 Artix-7 120 MHz 布局布线阶段暴露的五类关键路径完成寄存切分与预计算收敛：

| 优化项 | 所属模块与文件 | 关键改动 | 周期影响与收敛效果 |
| --- | --- | --- | --- |
| P0 | `vector_subsystem`（`rtl/npu/conv/vector/vector_subsystem.sv`） | 逐拍寄存 `add_burst_eligible_q`，以寄存后的资格标志驱动突发路径与常规引擎的启动门控 | 0 额外周期；切断 `lhs_base_int_reg -> addb_eligible -> start` 的 20 级启动级联 |
| P1-C2 | `ps_result_ring_bridge`（`rtl/npu/writeback/bridge/ps_result_ring_bridge.sv`） | 预寄存当前 IS 读槽位基址（拆分为 `is_rd_base_lo_q`、`is_rd_base_hi_q`、`is_rd_base_hi_p1_q`）与末行号 `is_rd_last_row_q`，读地址仅执行低 4 位加法与高位二选一 | 0 额外周期；切断 `is_rd_slot_q -> 12 位进位链 -> BRAM 使能与地址` 组合深度 |
| P1-C3 | `vec_requant`（`rtl/npu/writeback/requant/vec_requant.sv`） | 以两级全寄存输入缓冲（`in_buf_*_q` 与 `skid_*_q`）替代带组合旁路的单槽缓冲，送入七级量化流水线的数据全部由本地寄存头槽 `in_buf_*_q` 驱动 | 彻底切断 BRAM 读出端口 `DOADO` 直通 `u_product` 乘法器入口的跨模块组合路径 |
| P2-C5/C6 | `npu_matrix_engine`（`rtl/npu/top/npu_matrix_engine.sv`） | 寄存偏置基址非零标志 `bias_base_nonzero` 与 `controller_bias_base_nonzero`，并在 `frame_command_start` 拍预锁存 `frame_exec_bias_addr_q` 与 `frame_exec_bias_zero_q` | 0 额外周期；消除 32 位归约高扇出网络，切断 32 位偏置地址进位链至 `exec_bias_present` 与 BRAM 地址的 14 级路径 |
| P2-S16 | `vector_subsystem`（`rtl/npu/conv/vector/vector_subsystem.sv`） | 在 `g_s16_spatial` 的 64 位偏置加法器出口插入单级 valid/ready 流水寄存器（`s16_qreq_valid_q`、`s16_qreq_tag_q`、`s16_qreq_acc_q`、`s16_qreq_mul_q`、`s16_qreq_shift_q`、`s16_qreq_min_q`、`s16_qreq_max_q`） | 保持 `ENABLE_VECTOR_S16_SPATIAL=1'b1`，切断 21 级 `wide_error_s1_q` 跨模块关键路径 |

上述补丁完成后，完整 SoC Verilator 回归 4/4 全部以 0-LSB 误差通过（包含 ResNet-8、MobileNetV1、`verify_ops` 15/15 与 `mnist_cnn_hw`），零阶优化系统仿真同步通过。

## Plan C 硬件命令流与统一 64 KiB 三路共享 SRAM 现状

### Plan C 硬件命令流提取器（`npu_cmd_fetcher`）

提交 `f7699cf4` 在 `rtl/axi_top/npu_axil_top.sv` 中集成独立硬件命令流提取器 `rtl/axi_top/npu_cmd_fetcher.sv`。该模块与 `npu_top` 分时共享同一条 64 位 AXI4 只读通道，仅在计算主体空闲、无在途总线事务且无待处理启动脉冲时接管读通道，按 64 位描述符突发拉取配置流，并直接写入 `npu_axil_reg_if` 的内部寄存器写端口。由于不包含独立片上指令缓存阵列，其综合资源与时序开销紧凑：

- ASIC 逻辑综合面积增量为 **+1.22 kGE**，触发器总量为 **74 个**。
- Xilinx Artix-7 器件综合与布局布线评估下，组合逻辑深度为 **10 级**，满足 120 MHz 时钟约束且不引入新的关键路径。

### 统一 64 KiB 三路共享 SRAM

提交 `4b4a3104` 在 `rtl/npu/buffers/ia_ps_channel_ram.sv`、`rtl/npu/buffers/ia_ps_shared_ram.sv` 与 `rtl/axi_top/npu_local_sram_router.sv` 中将片上共享存储统一为单一 64 KiB 物理池，取消独立物理暂存区阵列，并支持逐层动态存储体分区：

- 物理容量与映射：由 8 个容量为 8 KiB 的 128 位宽、512 行同步单读单写物理存储体构成，支持 16 位逐字节写掩码。在 Xilinx 7 系列 FPGA 上，每个 8 KiB 存储体映射为 2 块 `RAMB36E1` 的完整数据位（8 个存储体合计 **16 块 `RAMB36E1`**，奇偶校验位不计入软件可见容量）；在 ASIC 配置下，由 `smic40_sram_1r1w` 实例化 **32 个 `RAMTP128X16`** 宏单元实现。
- 动态分区机制：软件或离线编译器通过 `REG_SHARED_SCRATCH_BANKS`（偏移 `0x118`）在输入激活缓存（IA）、部分和缓存（PS）与片上暂存区三者之间按层划拨物理存储体。复位默认分配 6 个存储体（48 KiB）给片上暂存区，保留 1 个存储体（8 KiB）给 IA 与 1 个存储体（8 KiB）给 PS；将该寄存器写为 0 时关闭片上地址拦截，全部 64 KiB 归 IA 与 PS 共用。
- 时序收敛结构：`ia_ps_shared_ram.sv` 对 PS 读返回路径采用寄存器化两级 4:1 选择结构（每比特 2 级 LUT6），对 IA 读返回路径采用单级 4:1 选择结构（每比特 1 级 LUT6）；`npu_local_sram_router.sv` 对未命中片上拦截区间的访问提供零气泡外部直通，避免宽存储多路选择恶化 120 MHz 时序。

## RTL 与量化组织

每个模块或 package 使用独立源文件。NPU 文件长度以少于 1,500 行为维护目标，同一字段的流水状态使用阶段数组。算术、比较、选择、移位及通用存储由标准可综合 RTL 描述，资源由综合工具推断，说明性注释使用中文。

`vec_requant` 管理配置、参数访问、WS/IS 顺序、两级全寄存输入缓冲（`in_buf_*_q` 与 `skid_*_q`）和输出组装，`requant_compute_lane` 实现 INT8/INT16 的单通道量化。逐张量参数广播到通道入口，逐通道参数按元素读取。七级算术流水线由通用乘法、移位、舍入和裁剪组成。FPGA 的两个计算通道每八个发射周期处理一行，256 行输入缓冲保存阵列结果。

向量深度卷积在 `SHARED_QUANT_ENABLE` 配置下通过量化请求接口共享 `vec_requant`；本地向量配置通过共用标量乘法与舍入单元完成相应运算。Add、平均池化和 Softmax 复用本地标量算术；其中 `vector_add_s8_burst` 采用 64 字节（8 拍）双子批次交错突发架构，将 Artix-7 组合深度控制在 13 级以内。各配置的数值与周期行为独立检查，具体接口见 [量化说明](unified_requant.md)。

## 同步存储

公共 `regfile` 使用同步读取、按组写入掩码和读使能保持。需要 SRAM 的 ASIC 配置经 `smic40_sram_1r1w` 映射至工艺库宏。状态与有效标志决定数据可用性，数据阵列采用适合目标存储的读写模板。

生产配置的 `IA_COMPACT_ENABLE=0`，量化输入缓冲为 513 × 256 = **131,328 位**。ASIC 使用 **33 个 `RAMTP1024X16`**，物理容量为 **540,672 位**。每行最后一个宽度切片仅使用一位，其他位的写掩码关闭。同步读取暂停时保存宏输出及读取选择状态。

在 7 × 8 KiB 基础生产配置下，完整 ASIC 结构包含 **60 个 `RAMTP128X16`** 和 **105 个 `RAMTP1024X16`**，合计 **165 个 SRAM 宏**；切换至 8 × 8 KiB 统一 64 KiB 共享存储配置时，共享数据存储体对应 **32 个 `RAMTP128X16`** 宏单元。结构检查保留 256 个阵列计算单元与 16 个向量 PE。实际单元面积和时序由 DC 读取标准单元库及 SRAM 库后生成。

## 功能与结构检查

完整 FPGA 与 ASIC 功能检查覆盖矩阵运算、容量边界、输出模式、紧凑输入格式、统一 64 KiB 三路动态分区、源与目的地址安全重叠以及 Plan C 硬件命令流执行，并检查帧地址、FIFO、DMA、复位和错误恢复。模块级验证覆盖完整算术输入、暂停、清空、同周期事件和必要的四态行为。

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

板级布局布线入口如下：

```bash
VIVADO_RUN_IMPL=1 vivado -mode batch -source scripts/fpga/vivado_synth_fpga.tcl \
  -tclargs build/vivado_fpga_150_impl
```

DC 生产入口默认请求 5,000 个不同建立时间端点和 5,000 个不同保持时间端点，同时导出完整路径、分层面积、设计检查及 SRAM 时钟弧检查。完整运行参数见 [ASIC 综合配置](asic_npu_r16_150.md)。
