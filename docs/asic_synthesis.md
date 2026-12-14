# ASIC 综合与路径优化

综合使用 SMIC40 RVT 标准单元和双端口 SRAM 时序库。启用 `ASIC_SRAM` 的存储模块通过 `asic/rtl/smic40_sram_1r1w.sv` 映射到 `RAMTP128X16` 或 `RAMTP1024X16`，宏的面积和时序均参与综合统计。

## ASIC 优先设计约束与面积协同优化

NPU 的 RTL 架构演进与时序收敛以 ASIC 面积、触发器开销和工艺可移植性为首要约束，所有面向 FPGA 频率收敛（如 Artix-7 120 MHz 布局布线收敛补丁 `03a6f1a4`）或算子吞吐优化的改动均需同时通过 ASIC 综合评估：

1. **零 FPGA 原语与综合属性约束**：计算数据通路、控制状态机、命令流提取器与时序切分寄存器均使用标准可综合 SystemVerilog 描述，禁止在通用 RTL 中引入 `DSP48E1`、`RAMB36E1`、`CARRY4`、`FDRE` 等 FPGA 器件原语，也不依赖 `dont_touch`、`use_dsp`、`keep`、`max_fanout` 等厂商综合属性强制控线。顶层时钟门控仅在 `XILINX_FPGA` 或 `XILINX_CLK_WIZ_IP` 条件编译分支内例化 `BUFGCE`，ASIC 分支使用标准锁存门控；片上 SRAM 映射统一经由 `asic/rtl/smic40_sram_1r1w.sv` 封装。
2. **保持 `ENABLE_VECTOR_S16_SPATIAL=1'b1`**：`rtl/npu/top/npu_top.sv`、`rtl/axi_top/npu_axil_top.sv` 与 `rtl/axi_top/axil_top_with_ram.sv` 默认保持 `ENABLE_VECTOR_S16_SPATIAL=1'b1`，保留完整 INT16 空间向量运算能力。涉及该通道的跨模块长路径通过标准寄存器切分收敛（例如提交 `03a6f1a4` 在 `vector_subsystem.sv` 的 `g_s16_spatial` 64 位偏置加法器出口插入单级 valid/ready 流水寄存器 `s16_qreq_*_q`），不以裁剪该功能参数换取面积或时序裕量。
3. **保持 `ws_systolic_array.sv` 原貌**：提交 `01edc91b` 将 `rtl/npu/compute/ws_systolic_array.sv` 恢复至 `8f9b9124` 的原始阵列结构，不在脉动阵列内部按行插入额外的权重交换拆链改动。阵列之外的关键路径统一通过外围控制预锁存（如 `npu_matrix_engine.sv` 中的 `frame_exec_bias_addr_q` 与 `frame_exec_bias_zero_q`）、结果桥基址预寄存（`ps_result_ring_bridge.sv`）以及量化入口两级全寄存缓冲（`vec_requant.sv`）完成收敛。
4. **控制面与共享存储增量约束**：Plan C 硬件命令流提取器 `npu_cmd_fetcher.sv`（提交 `f7699cf4`）复用现有内部寄存器写端口且不含独立指令缓存，ASIC 逻辑综合仅增加 **+1.22 kGE** 与 **74 个触发器**；统一 64 KiB 三路共享 SRAM（提交 `4b4a3104`）取消独立片上暂存区阵列，以 8 个 8 KiB 物理存储体（ASIC 侧映射为 32 个 `RAMTP128X16` 宏）完成输入激活、部分和与片上暂存区的动态复用。

### `vector_add_s8_burst` 面积与时序协同优化

提交 `e7541ded` 在 `rtl/npu/conv/vector/vector_subsystem.sv` 中对独立 8 位有符号逐元素加法突发单元 `vector_add_s8_burst` 及准入判定逻辑 `add_burst_elig_chk` 实施 ASIC 面积与时序协同重构：

- 将单次突发块尺寸由 128 字节（16 拍）收缩为 64 字节（8 拍），改为 2 × 8 组交错子批次执行。
- 原地复用 `buf_a` 承担输出打包缓冲，以紧凑标量寄存器替换完整配置结构体寄存器，大幅压缩触发器阵列的位宽与深度。
- 引入 1 周期提前预读寄存器 `acc_wb_rd_q`，将缓冲读取与 32 位加法操作解耦。
- 将 `add_burst_elig_chk` 的地址重叠判定收窄为 21 位 `|O-A|` 与 `|O-B|` 比较，缩短组合比较链。

| 指标 | 128 字节突发版本 | 64 字节协同优化版本（`e7541ded`） | 变化幅度 |
| --- | ---: | ---: | ---: |
| ASIC `cmos2` 总面积（GE） | 106,448 | 29,928 | **-71.9%** |
| ASIC `cmos2` 触发器数量（FF） | 11,907 | 2,708 | **-77.3%** |
| `vector_add_s8_burst` `cmos2` 组合深度 | 72 | 68 | -4 级 |
| `add_burst_elig_chk` `cmos2` 组合深度 | 65 | 45 | -20 级 |
| Artix-7 组合深度与延时（主通路 / 准入判定） | — | 13 级（5.55 ns）/ 13 级（4.55 ns） | 收敛至 `<= 13` 级 |

上述优化在保持完整 SoC Verilator 0-LSB 数值一致性的前提下，将独立 `ADD_S8` 突发单元的 ASIC 等效门数降低 **71.9%**，触发器数量降低 **77.3%**。

## 环境与初始综合

设置 `STD_ROOT` 与 `SRAM_ROOT`，分别指向标准单元库和 SRAM 库。默认采用 TT、1.1 V、25 ℃。

```sh
make -C asic/synthesis syn \
  STD_ROOT="$STD_ROOT" SRAM_ROOT="$SRAM_ROOT" \
  TARGET_FREQ_MHZ=50 COMPILE_MODE=quick MAX_CORES=1
```

初始综合采用 50 MHz、单进程和较低优化强度。Design Compiler 的 `compile` 执行标准映射，`quick` 使用较低的面积优化强度；`standard` 使用较高的映射优化强度；`ultra` 调用 `compile_ultra`。

默认硬件参数来自 `config/npu.mk`：16×16 阵列、64 位 AXI4、九个 2 KiB 共享存储体、`IA_CACHE_BLOCKS=2` 和 `PS_FRAME_COUNT=4`，采用全并行量化。基础 FPGA 参数保存在 `config/npu_fpga.mk`，包含七个 8 KiB 共享存储体、`IA_CACHE_BLOCKS=4` 和 `PS_FRAME_COUNT=16`，可通过 `NPU_CONFIG` 选择该配置进行 ASIC 结构检查；统一 64 KiB 三路共享存储配置采用八个 8 KiB 存储体。16 路向量计算的 150 MHz ASIC 配置见 [ASIC NPU 生产配置](asic_npu_r16_150.md)。

`prepare-rtl` 在构建目录生成综合输入，将带默认值的输入端口转换为显式连接。RTL 源码、生成文件和综合结果分别保存在源码目录、构建目录的 `sources/` 以及构建目录根部。

## 量化输出缓冲的 SRAM 实现

`requant_group_buffer` 在 `ASIC_SRAM` 配置下，通过 `smic40_sram_1r1w` 保存完整的量化输入行。每行包含所有通道的 INT32 数据和一个 tile 完成标记，读写地址、读使能及输出保持方式与模块接口一致。控制状态在复位或 `i_clear` 时清空，SRAM 数据阵列保持独立。

基础 FPGA 的七个 8 KiB 共享存储体配置采用两个量化计算通道，分组缓冲参数为 `p_lanes=16`、`p_rows=512`。使用 ASIC 编译定义展开同一容量配置，得到以下结构：

| 项目 | 数值 |
|---|---:|
| 每行逻辑位宽 | 513 bit |
| 逻辑深度 | 512 行 |
| 有效存储容量 | 262,656 bit，32,832 byte |
| SRAM 宏型号 | `RAMTP1024X16` |
| 深度方向分组 | 1 组，宏深度 1024 行 |
| 每组宽度方向宏数量 | 33 |
| SRAM 宏总数 | 33 |
| 物理存储容量 | 540,672 bit，66 KiB |

每行未使用的高 15 位补零，其写掩码关闭。读写双方使用原始行地址，完整行数据和 tile 标记在同一同步读取边沿更新。宏封装按逻辑深度选择 128 行或 1024 行宏；位宽和深度方向均按参数计算宏数量。逻辑地址只访问声明的 512 行，其余物理行不参与缓冲容量计算。FPGA 和通用仿真配置继续使用同步读出的 `regfile`。

从仓库根目录运行对应的 ASIC 展开命令：

```sh
make -C asic/synthesis elaborate \
  NPU_CONFIG="$PWD/config/npu_fpga.mk" \
  STD_ROOT="$STD_ROOT" SRAM_ROOT="$SRAM_ROOT"
```

RTL 展开并链接库之后，综合流程生成 `npu_top_requant_storage.rpt`。报告逐一列出量化缓冲区的宏数量、物理容量和 `regfile` 子实例数量。上述参数应显示 33 个宏、540,672 个物理存储位和零个 `regfile` 子实例。检查通过后再执行标准单元映射。

修改 RTL 后，从源码重新执行 `prepare-rtl`、分析和展开，以生成包含 SRAM 实例的新 DDC。分模块综合使用新生成的展开结果，并将公共 RTL、存储器封装、模块参数和子模块结果共同纳入源文件检查。

## 前 100 条最大延时路径

每轮综合生成以下文件：

| 文件 | 内容 |
|---|---|
| `npu_top_top100_delay.csv` | 按单元和网络传播延时之和排序的 100 条路径 |
| `npu_top_top100_delay.rpt` | 对应路径的逐引脚到达时间、增量延时及单元型号 |
| `npu_top_top100_slack.rpt` | 按时序裕量排序的路径及完整约束信息 |
| `npu_top_summary.rpt` | 时钟周期、建立时间裕量和保持时间裕量 |
| `npu_top_area.rpt` | 总单元面积与各层次面积 |

延时排序包含满足约束的路径。每个受约束终点取最大延时路径，然后进行全局排序。优化对象为其中重复出现的组合逻辑结构，包括地址运算、选择网络、编解码和反馈控制。

```sh
python3 scripts/asic/analyze_top_paths.py --run "$SYN_OUTPUT"
```

分析程序生成 `top_paths.json` 和 `top_paths.md`，统计各逻辑区域在 100 条路径中的出现次数和延时贡献。

## 分阶段频率提升流程

完成路径分析和 RTL 修改后，先在相同的 50 MHz 条件下重新综合并运行功能仿真。比较修改前后的路径延时、逻辑级数、面积及周期数。随后依次采用 150 MHz、400 MHz 及更高目标频率。

设计未改变时，可使用已映射 DDC 进行增量优化：

```sh
make -C asic/synthesis syn \
  STD_ROOT="$STD_ROOT" SRAM_ROOT="$SRAM_ROOT" \
  TARGET_FREQ_MHZ=150 COMPILE_MODE=standard MAX_CORES=1 \
  DESIGN_CHECKPOINT="$MAPPED_DDC" DESIGN_INCREMENTAL=1
```

各阶段使用独立的 `PROJ_TEMP` 保存结果。RTL 改变后，重新执行分析和展开；已展开的 DDC 用于同一份 RTL 的约束或优化参数调整。

SDC 为时钟周期预留 10% 建立时间不确定度和不超过 0.125 ns 的保持时间不确定度，输入与输出的最大接口延时各为时钟周期的 20%。综合报告分别给出建立与保持检查结果。布局布线阶段继续使用真实时钟树、布线寄生和工艺角完成时序分析。

## 部分和存储比较

`scripts/asic/run_ps_synthesis.py` 提供固定 16×16 阵列、64 位 AXI 和共享数据 RAM 的完整 NPU 综合入口。通过 `--source-root` 指定实现所在的工作目录，直接 INT32 分支同时设置 `--force-raw`。通过 `--frequency` 与 `--compile-mode` 选择阶段参数。`--checkpoint` 复用 DDC，`--incremental` 对已映射结果进行增量优化。

比较时，两种实现采用相同频率、单元库、SRAM 库、接口约束和综合强度。目录 SRAM、编解码器、分配器和反馈控制均计入实现成本。性能测量另行记录共享数据 RAM 与目录 RAM 的物理字节数。

## 分模块综合

对于完整 NPU，先生成展开后的 DDC，再按依赖顺序综合各模块：

```sh
python3 scripts/asic/run_ps_synthesis.py --elaborate-only \
  --std-db "$PS_STD_DB" --libs "$MEM_DB_PATH" --out build/ps_cost/elaborated
python3 scripts/asic/partition_synthesis.py \
  --elab-ddc build/ps_cost/elaborated/npu_top_elab.ddc \
  --std-db "$PS_STD_DB" --libs "$MEM_DB_PATH" \
  --cache build/ps_cost/module_cache --out build/ps_cost/mapped
```

综合结果按源文件、模块参数、子模块结果、频率和时序库的摘要保存。相同模块可在不同的部分和实现中复用；相关源文件或子模块改变时，重新综合受影响的模块。默认每个模块最多运行 300 秒，常驻与交换内存合计限制为 8 GiB，可通过 `--timeout` 和 `--max-memory-gib` 调整。

每个模块保留接口功能并独立映射。完整设计的路径分析在组合后的 NPU 上执行，覆盖跨模块路径。逻辑缓存容量和 SRAM 宏物理容量分别统计，宏的深度与位宽填充计入物理容量和面积。
