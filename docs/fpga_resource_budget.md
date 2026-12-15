# FPGA 资源与时序规划

## 整体目标

完整 `soc_top` 的布局前 LUT 目标为 **50,000**，目标器件为 Artix-7 `xc7a200tfbg484-3`。当前板级实现已完成 **120 MHz** 时序收敛并开展拥塞与控制集治理，远期工作频率目标为 **150 MHz**（周期约束为 **6.666667 ns**）。寄存器间组合路径原则上控制在 **10 个组合单元**以内，关键路径按少于 7 级的方向优化，经过瘦身后的向量控制与配置模块最长组合逻辑级数均收敛至 **≤ 12 级**。建立时间、保持时间与布线拥塞等级均以实际器件布局布线结果为准。

LUT 统计包含逻辑 LUT、分布式 RAM 和 SRL，资源范围包括 NPU、PicoRV32、CPU RAM 接口、AXI 互连及外设。触发器、DSP、RAMB36、RAMB18 与唯一控制集（Unique Control Sets）分别报告。布局前原语数量和布局后 Slice LUT 数量分别保存。当前测量、源码摘要和各项目标状态见 [完整 SoC 检查](fpga_150mhz_optimization.md)，完整实现交接见 [完整 SoC 与 ASIC NPU 实现说明](fpga_optimization_handoff.md)。

## 生产配置

| 项目 | 配置 |
| --- | --- |
| 计算阵列 | 16 × 16，共 256 个计算单元 |
| FPGA 向量并行度 | 8 个 PE |
| 数据流与精度 | WS、IS，INT8、INT16，INT32 部分和 |
| 总线 | 64 位，读取和写入各 4 个在途事务 |
| 共享存储 | 7 × 8,192 字节（基础配置）或 8 × 8,192 字节（统一 64 KiB 三路共享配置） |
| im2col 缓存与直通 | 4,096 字节（128 字节缓存行），支持 128 位本地 SRAM 直通读通道 |
| 部分和 | 16 帧，49,152 字节 RAW 存储空间（统一配置支持动态三路分区） |
| 量化 | 2 个计算通道，16 个元素分 8 批处理，256 行输入缓冲 |
| CPU | PicoRV32，乘除法启用，256 KiB RAM |

配置由 [config/npu_fpga.mk](../config/npu_fpga.mk) 和生产顶层参数共同确定。功能、计算规模、数据位宽、缓存容量与公开接口行为保持明确的检查记录。

## 布局后资源剖面与拥塞控制预算

在 Vivado 2024.2.1 对 `fpga_top_a7`（`xc7a200tfbg484-3`，120 MHz）执行 `place_design -directive Explore` 时，布局后资源统计（`fpga_top_a7_utilization_placed.rpt`）反映出较高的 LUT6 密度与控制集压力，并在东向出现 **32×32（五级）**、西向出现 **16×16（四级）** 全局布线拥塞：

| 资源项 | 布局后占用 | 器件可用量 | 利用率 | 拥塞与控制集影响 |
| --- | ---: | ---: | ---: | --- |
| Slice LUTs（总计） | 67,721 | 133,800 | 50.61% | 逻辑 LUT 66,089，存储 LUT 1,632（分布式 RAM 1,574、SRL 58） |
| LUT6 原语 | 24,994 | — | — | 高比例 6 输入查找表与宽多路选择锥加剧局部布线拥塞 |
| MUXF7 / MUXF8 | 958 / 147 | 66,900 / 33,450 | 1.43% / 0.44% | 宽位宽选择树集中于写回桥接、向量控制与共享存储读回路径 |
| Slice Registers（总计） | 46,386 | 267,600 | 17.33% | 24,057 FDRE、21,837 FDCE、365 FDPE、127 FDSE |
| 唯一控制集（Unique Control Sets） | 1,168 | 33,450 | 3.49% | 异步复位（FDCE/FDPE）与高扇出 CE 混布，限制 Slice 寄存器共享打包 |
| Block RAM Tile | 139 | 365 | 38.08% | 126 个 `RAMB36E1` 与 26 个 `RAMB18E1` |
| DSP48E1 | 296 | 740 | 40.00% | 阵列与算术单元映射，部分非必要地址乘法可通过移位加法释放 |

针对上述资源瓶颈，项目已合并四组面积与控制集瘦身优化（提交 `c70e4e3f`、`c1a7397f`、`1bcdedd8` 与 `ac0ffddb`），累计削减了超过 10,000 个异步复位触发器（`FDCE/FDPE`）与超过 2,000 个 LUT，并消除多处高扇出反压热点与冗余 DSP：

| 优化批次 | 覆盖范围 | 实测净减资源与结构收益 |
| --- | --- | --- |
| `area-opt-1`（`c70e4e3f`） | `axi_dual_block_dma`、`axi_linear_block_dma`、`ps_result_ring_bridge`、`ia_ps_channel_ram` | 环形 2 槽写缓冲切断 `m_axi_wready` 至 CE 扇出；`axi_linear_block_dma` DSP 从 1 降至 0；`ps_result_ring_bridge` LUT6 从 1,207 降至 815、MUXF 从 28 降至 14、级数从 11 降至 8；`ia_ps_channel_ram` 拆分两级 MUX |
| `area-opt-2`（`c1a7397f`） | `vec_requant`、`ia_loader_ctrl`、`kernel_loader_ctrl`、`vector_subsystem`、`npu_axil_reg_if` | 5 组模块合计净减 **1,513 LUT**、**530 LUT6**、**1,152 FF**、**4,583 FDCE/PE** 与 **2 DSP** |
| `area-vec-ctrl-slim`（`1bcdedd8`） | `vector_control`、`vector_operand_store`、`npu_task_configuration` 等 4 个模块 | 4 个模块合计净减 **579 LUT**、**2,468 FDCE**、**2 DSP** 与 **175 MUXF**，最长逻辑级数均收敛至 **≤ 12 级** |
| `phase1-a-im2col-v2`（`ac0ffddb`） | `conv_im2col_frontend` | 剥离数据通路非必要异步复位，**FDCE 从 3,137 降至 65（降幅 98.5%）** |

![Artix-7 120 MHz 布线拥塞定位与控制集瘦身治理架构](figures/vivado_congestion_controlset_opt.png)

## 模块优化方法

| 范围 | 主要检查内容 |
| --- | --- |
| im2col | 坐标递推、符号与边界判断、窗口选择、预取状态、数据通路异步复位剥离（FDCE 瘦身） |
| 量化 | 统一单通道算术、参数广播、分时控制、移位与舍入、两级全寄存输入缓冲 |
| 数据加载 | DMA 完成条件、命令准备、同步参数读取、索引位宽、移位加法替代地址乘法、环形写缓冲切分反压扇出 |
| 向量计算 | 操作数存储、固定 PE 分组、标量运算共享、写回选择、控制集收敛与宽 MUX 压缩 |
| 部分和与缓存 | 同步读取、按组写入、有效状态、数据与元数据寿命、两级读回多路选择 |
| 调度与配置 | 尾部尺寸、容量计算、已保存条件、输出使能与配置寄存器精简 |
| SoC | AXI 请求与响应、地址生成、存储端口、处理器接口与命令流预取 FIFO |

独立模块测量用于分析具体表达式、LUT6 占比和控制集数量。完整 SoC 测量用于计算总资源、唯一控制集与最长组合路径；跨模块共用逻辑单独统计，独立模块面积不直接相加。候选方案同时检查 LUT、LUT6、FF、FDCE/FDPE、DSP、RAM、路径级数和拥塞等级变化。

## RTL 组织与综合脚本约束

每个设计模块或 package 使用独立源文件，NPU 文件以少于 1,500 行为维护目标。同一字段的流水寄存器使用数组，各阶段保留明确的更新条件。位宽、符号或数值含义不同的中间结果分别声明。数据通路触发器仅在状态机、有效标志与握手信号上保留复位，避免对宽数据寄存器挂接非必要异步复位而增加控制集数量。

算术、选择、比较、移位和存储使用标准可综合 RTL，由工具自动映射资源。提交 `f36d77f7` 已清除 `ia_ps_channel_ram.sv` 与 `npu_cmd_fetcher.sv` 中的强制存储属性，工程规范**严格禁止在业务 RTL 中强制指定 `ram_style`、`p_ram_style` 或 `rom_style`**。同步存储的读使能、输出保持和写掩码参与功能验证。说明性注释使用中文，模块职责与接口见 [模块组织](rtl_module_layout.md)。

在 Vivado 综合与实现脚本中，采用拥塞感知指令组合以替代高聚集度的 `Explore` 策略：

- `scripts/fpga/vivado_implement_mapped_soc.tcl` 与 `scripts/fpga/vivado_synth_soc.tcl` 默认配置为 `opt_design -directive ExploreArea`、`place_design -directive AltSpreadLogic_high`、`phys_opt_design -directive AggressiveExplore` 与 `route_design -directive AlternateCLBRouting`。
- `fpga/vivado/tflm_ai_dsa_soc/scripts/run_batch_impl.tcl` 默认实现策略配置为 `Congestion_SpreadLogic_high`。

## 验证与实现

每个算术变换与控制集瘦身改动先检查完整输入范围及必要的四态行为，再执行相关模块和完整 NPU 功能检查。集成任务覆盖 WS/IS、逐张量/逐通道、INT8/INT16、尾部尺寸、非对齐传输、总线等待、复位和错误恢复。

综合分析保存源码摘要、完整参数、工具版本、映射资源、唯一控制集、拥塞报告和连接路径。FPGA 时序与布线收敛由目标器件布局布线结果确认。ASIC 使用独立的 **3,500,000** 总单元面积目标和相同的 150 MHz 频率要求，生产配置与运行入口见 [ASIC 综合配置](asic_npu_r16_150.md)。
